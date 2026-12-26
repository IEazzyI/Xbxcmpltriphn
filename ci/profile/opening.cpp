#include "opening.h"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <system_error>
#include <vector>

#include <strings.h>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/log.h>
}

namespace fc3 {
namespace {

namespace fs = std::filesystem;

// The film: 1557 frames of 1280x720 at 30 per second with 8 sound tracks. The first seven are
// mono voices (the first one English), the last one is stereo music and effects.
constexpr uint32_t kFrames = 1557, kTracks = 8;
constexpr uint64_t kUsualOffset = 1203675505;

uint32_t Little(const uint8_t* at) {
  return uint32_t(at[0]) | uint32_t(at[1]) << 8 | uint32_t(at[2]) << 16 | uint32_t(at[3]) << 24;
}

bool IsFilm(const uint8_t* h) {
  return std::memcmp(h, "BIK", 3) == 0 && Little(h + 8) == kFrames && Little(h + 20) == 1280 &&
         Little(h + 24) == 720 && Little(h + 28) == 30 && Little(h + 32) == 1 &&
         Little(h + 40) == kTracks;
}

fs::path Child(const fs::path& dir, const char* name) {
  std::error_code error;
  for (const auto& entry : fs::directory_iterator(dir, error)) {
    if (strcasecmp(entry.path().filename().c_str(), name) == 0) return entry.path();
  }
  return {};
}

// Where the film starts inside the archive, or -1.
int64_t Find(std::ifstream& archive) {
  uint8_t header[44];
  archive.seekg(kUsualOffset);
  if (archive.read(reinterpret_cast<char*>(header), sizeof header) && IsFilm(header)) {
    return kUsualOffset;
  }
  // Another pressing of the disc: look through the whole archive.
  archive.clear();
  archive.seekg(0);
  std::vector<uint8_t> block(8 << 20);
  size_t kept = 0;
  int64_t base = 0;
  while (archive) {
    archive.read(reinterpret_cast<char*>(block.data() + kept),
                 static_cast<std::streamsize>(block.size() - kept));
    const size_t size = kept + static_cast<size_t>(archive.gcount());
    if (size < sizeof header) break;
    const size_t last = size - sizeof header;
    for (size_t i = 0; i <= last; ++i) {
      const auto* found = static_cast<const uint8_t*>(std::memchr(&block[i], 'B', last - i + 1));
      if (!found) break;
      i = static_cast<size_t>(found - block.data());
      if (IsFilm(found)) return base + static_cast<int64_t>(i);
    }
    kept = sizeof header - 1;
    std::memmove(block.data(), block.data() + size - kept, kept);
    base += static_cast<int64_t>(size - kept);
  }
  return -1;
}

struct Track {
  int stream = -1;
  AVCodecContext* decoder = nullptr;
  int rate = 0, channels = 0;
  std::vector<float> samples;  // interleaved

  bool Open(AVStream* source) {
    stream = source->index;
    const AVCodec* codec = avcodec_find_decoder(source->codecpar->codec_id);
    if (!codec) return false;
    decoder = avcodec_alloc_context3(codec);
    return decoder && avcodec_parameters_to_context(decoder, source->codecpar) >= 0 &&
           avcodec_open2(decoder, codec, nullptr) >= 0;
  }

  void Take(const AVPacket* packet, AVFrame* frame) {
    if (avcodec_send_packet(decoder, packet) < 0) return;
    while (avcodec_receive_frame(decoder, frame) >= 0) {
      rate = frame->sample_rate;
      channels = frame->ch_layout.nb_channels;
      const auto format = static_cast<AVSampleFormat>(frame->format);
      const bool planar = av_sample_fmt_is_planar(format);
      const bool floats = av_get_packed_sample_fmt(format) == AV_SAMPLE_FMT_FLT;
      for (int i = 0; i < frame->nb_samples; ++i) {
        for (int c = 0; c < channels; ++c) {
          const uint8_t* data = frame->extended_data[planar ? c : 0];
          const int at = planar ? i : i * channels + c;
          samples.push_back(floats ? reinterpret_cast<const float*>(data)[at]
                                   : reinterpret_cast<const int16_t*>(data)[at] / 32768.0f);
        }
      }
    }
  }

  // One channel at 48 kHz, frame `n`.
  float At(size_t n, int channel) const {
    if (!rate || !channels) return 0;
    const double position = double(n) * rate / 48000.0;
    const size_t i = static_cast<size_t>(position), count = samples.size() / channels;
    if (i + 1 >= count) return 0;
    const int c = std::min(channel, channels - 1);
    const float t = float(position - double(i));
    return samples[i * channels + c] * (1 - t) + samples[(i + 1) * channels + c] * t;
  }

  ~Track() { avcodec_free_context(&decoder); }
};

bool Decode(const fs::path& film, const fs::path& output, int voice) {
  av_log_set_level(AV_LOG_FATAL);
  AVFormatContext* format = nullptr;
  if (avformat_open_input(&format, film.c_str(), nullptr, nullptr) < 0) return false;
  Track music, speech;
  int audio = 0;
  bool opened = false;
  for (unsigned i = 0; i < format->nb_streams; ++i) {
    AVStream* stream = format->streams[i];
    if (stream->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) {
      stream->discard = AVDISCARD_ALL;
      continue;
    }
    std::fprintf(stderr, "intro: track %d id=%d rate=%d channels=%d\n", audio, stream->id,
                 stream->codecpar->sample_rate, stream->codecpar->ch_layout.nb_channels);
    if (audio == int(kTracks) - 1) {
      opened = music.Open(stream);
    } else if (audio == voice) {
      if (!speech.Open(stream)) speech.stream = -1;
    } else {
      stream->discard = AVDISCARD_ALL;
    }
    ++audio;
  }
  AVPacket* packet = av_packet_alloc();
  AVFrame* frame = av_frame_alloc();
  while (opened && av_read_frame(format, packet) >= 0) {
    if (packet->stream_index == music.stream) music.Take(packet, frame);
    if (packet->stream_index == speech.stream) speech.Take(packet, frame);
    av_packet_unref(packet);
  }
  av_frame_free(&frame);
  av_packet_free(&packet);
  avformat_close_input(&format);
  if (!opened || !music.rate || !music.channels) return false;

  const size_t frames = static_cast<size_t>(double(music.samples.size() / music.channels) *
                                            48000.0 / music.rate);
  std::vector<int16_t> mix(frames * 2);
  for (size_t n = 0; n < frames; ++n) {
    const float words = speech.At(n, 0);
    for (int c = 0; c < 2; ++c) {
      const float value = std::clamp(music.At(n, c) + words, -0.98f, 0.98f);
      mix[n * 2 + c] = static_cast<int16_t>(value * 32767.0f);
    }
  }
  std::ofstream out(output, std::ios::binary | std::ios::trunc);
  out.write(reinterpret_cast<const char*>(mix.data()),
            static_cast<std::streamsize>(mix.size() * sizeof(int16_t)));
  out.close();
  std::fprintf(stderr, "intro: %zu samples of sound ready\n", frames);
  return out.good() && frames > 0;
}

}  // namespace

bool PrepareOpening(const fs::path& game, const fs::path& output, int voice) {
  std::error_code error;
  const fs::path archive_path =
      Child(Child(Child(game, "worlds"), "fc3_main"), "fc3_main.dat");
  const fs::path stamp_path = output.string() + ".txt";
  const uintmax_t archive_size = archive_path.empty() ? 0 : fs::file_size(archive_path, error);
  const std::string stamp = "1 " + std::to_string(voice) + " " + std::to_string(archive_size);
  if (std::ifstream stream(stamp_path); stream) {
    std::string found;
    std::getline(stream, found);
    if (found == stamp && fs::exists(output, error)) return true;
  }
  fs::remove(output, error);
  if (archive_path.empty()) {
    std::fprintf(stderr, "intro: no worlds/fc3_main/fc3_main.dat\n");
    return false;
  }
  std::ifstream archive(archive_path, std::ios::binary);
  const int64_t offset = Find(archive);
  if (offset < 0) {
    std::fprintf(stderr, "intro: the opening film was not found\n");
    return false;
  }
  fs::create_directories(output.parent_path(), error);
  const fs::path film = output.string() + ".bik";
  {
    // Its header says how long it is.
    archive.clear();
    archive.seekg(offset + 4);
    uint8_t size[4] = {};
    archive.read(reinterpret_cast<char*>(size), 4);
    uint64_t left = uint64_t(Little(size)) + 8;
    archive.seekg(offset);
    std::ofstream out(film, std::ios::binary | std::ios::trunc);
    std::vector<char> block(1 << 20);
    while (left && archive) {
      archive.read(block.data(), static_cast<std::streamsize>(std::min<uint64_t>(left, block.size())));
      out.write(block.data(), archive.gcount());
      left -= static_cast<uint64_t>(archive.gcount());
    }
  }
  const bool done = Decode(film, output, voice);
  fs::remove(film, error);
  if (done) {
    std::ofstream(stamp_path, std::ios::trunc) << stamp << '\n';
  } else {
    fs::remove(output, error);
    std::fprintf(stderr, "intro: the sound of the film could not be decoded\n");
  }
  return done;
}

}  // namespace fc3
