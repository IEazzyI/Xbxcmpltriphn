import json, subprocess as sp, zipfile
from pathlib import Path
out=Path('build/samples')
def process(source,ok=True,env=None):
    dest=out/(source+'.zip')
    dest.unlink(missing_ok=True)
    res=sp.run(['build/macosx/rp',str(out/source),str(dest),'Export'],env=env)
    assert (res.returncode==0 if ok else res.returncode==1),source
    assert not Path(str(dest)+'.partial').exists() and dest.exists()==ok
    if ok:
        with zipfile.ZipFile(dest) as z:
            assert z.testzip()==None
            j=json.loads(z.read('report.json'))
            if source=='Mixed.ppc':
                assert j['unsupported']==1
            else: assert j['unsupported']==0
            if source in ['Sum.xex','Test.ISO']:
                assert j['entry']=='82001000' and j['title']=='52505453'
                assert j['translated']==9
            if source in ['Sum.xex','Vector.ppc']:
                z.extractall(out/source.split('.')[0])
        return dest.read_bytes()

process('Bad.xex',False)
process('Bad.ppc',False)
process('Sum.ppc',False,{'TEST_CANCEL':'1'})
process('Sum.ppc')
process('Mixed.ppc')
process('Vector.ppc')
assert process('Sum.xex')==process('Test.ISO')
print('PASS identical code for XEX and sparse XGD3 ISO, cancellation, unsupported and malformed files')
