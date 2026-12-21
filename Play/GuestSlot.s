// Linked separately at build time. A local compiler fills the section
// while packaging a new app. Installed pages remain read-only.
.section __TEXT,__forge,regular,pure_instructions
.p2align 4
.globl _ForgeGameImage
_ForgeGameImage:
.ascii "XBOXFORGE_SLOT_1"
.space 268435440, 0
