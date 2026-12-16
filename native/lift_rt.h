#pragma once
#include <stdint.h>
typedef uint8_t u8;typedef uint16_t u16;typedef uint32_t u32;typedef uint64_t u64;
typedef int8_t s8;typedef int16_t s16;typedef int32_t s32;typedef int64_t s64;typedef unsigned __int128 u128;typedef __int128 s128;
typedef union __attribute__((aligned(16))){u32 i[4];u64 q[2];float f[4];double d[2];u128 o;
 float vf __attribute__((vector_size(16)));double vd __attribute__((vector_size(16)));u64 vq __attribute__((vector_size(16)));
 u32 vi __attribute__((vector_size(16)));u16 vw __attribute__((vector_size(16)));u8 vb __attribute__((vector_size(16)));}V;
typedef struct{u64 r[16];V x[16];}C;
extern u64 g_img; void lift_icall(C*,u64);void lift_trap(C*,u32);
#define _MT(n,t) typedef t __attribute__((may_alias,aligned(1))) m##n;
_MT(8,u8)_MT(16,u16)_MT(32,u32)_MT(64,u64)_MT(F,float)_MT(D,double) typedef V __attribute__((may_alias,aligned(1))) mV;
#define M8(a) (*(m8*)(a))
#define M16(a) (*(m16*)(a))
#define M32(a) (*(m32*)(a))
#define M64(a) (*(m64*)(a))
#define MF(a) (*(mF*)(a))
#define MD(a) (*(mD*)(a))
#define MV(a) (*(mV*)(a))
#define DECL u64 r0,r1,r2,r3,r4,r5,r6,r7,r8,r9,r10,r11,r12,r13,r14,r15;V x0,x1,x2,x3,x4,x5,x6,x7,x8,x9,x10,x11,x12,x13,x14,x15;u8 cf=0,zf=0,sf=0,of=0,pf=0
#define _A(X) X(0)X(1)X(2)X(3)X(4)X(5)X(6)X(7)X(8)X(9)X(10)X(11)X(12)X(13)X(14)X(15)
#define _L(n) r##n=c->r[n];x##n=c->x[n];
#define _S(n) c->r[n]=r##n;c->x[n]=x##n;
#define LOAD _A(_L)
#define SAVE _A(_S)
#define _ZSP(z) zf=!t;sf=(u##z)t>>(z-1);pf=!(__builtin_popcount((u8)t)&1)
#define FADD(z) t=a+b;cf=t<a;of=(u##z)((a^t)&(b^t))>>(z-1);_ZSP(z)
#define FSUB(z) t=a-b;cf=a<b;of=(u##z)((a^b)&(a^t))>>(z-1);_ZSP(z)
#define FADC(z) u8 ci=cf;t=a+b+ci;cf=(u128)a+b+ci>>z;of=(u##z)((a^t)&(b^t))>>(z-1);_ZSP(z)
#define FSBB(z) u8 ci=cf;t=a-b-ci;cf=(u128)a<(u128)b+ci;of=(u##z)((a^b)&(a^t))>>(z-1);_ZSP(z)
#define _LG(z) cf=of=0;_ZSP(z)
#define FAND(z) t=a&b;_LG(z)
#define FOR(z) t=a|b;_LG(z)
#define FXOR(z) t=a^b;_LG(z)
#define FSHL(z) t=(u##z)((u128)a<<n);cf=(u128)a<<n>>z&1;of=cf^(t>>(z-1));_ZSP(z)
#define FSHR(z) t=(u##z)((u128)a>>n);cf=((u128)a<<1>>n)&1;of=a>>(z-1);_ZSP(z)
#define FSAR(z) t=(u##z)((s128)(s##z)a>>n);cf=((s128)(s##z)a*2>>n)&1;of=0;_ZSP(z)
#define FROL(z) n&=z-1;t=n?(u##z)(a<<n|a>>(z-n)):a;cf=t&1;of=cf^(t>>(z-1))
#define FROR(z) n&=z-1;t=n?(u##z)(a>>n|a<<(z-n)):a;cf=t>>(z-1);of=cf^(t>>(z-2)&1)
#define MUL32 u64 p=(u64)(u32)r0*b;r0=(u32)p;r2=p>>32;cf=of=r2!=0;
#define MUL64 u128 p=(u128)r0*b;r0=p;r2=p>>64;cf=of=r2!=0;
#define IMUL32 s64 p=(s64)(s32)r0*(s32)b;r0=(u32)p;r2=(u32)(p>>32);cf=of=p!=(s32)p;
#define IMUL64 s128 p=(s128)(s64)r0*(s64)b;r0=p;r2=(u64)(p>>64);cf=of=p!=(s64)p;
#define DIV32 u64 n=r2<<32|(u32)r0;if(!b||n/b>>32){SAVE;lift_trap(c,0);return;}r0=(u32)(n/b);r2=(u32)(n%b);
#define DIV64 u128 n=(u128)r2<<64|r0;if(!b||r2>=b){SAVE;lift_trap(c,0);return;}r0=n/b;r2=n%b;
#define IDIV32 s64 n=(s64)(r2<<32|(u32)r0),d=(s32)b;if(!d||n==INT64_MIN||n/d!=(s32)(n/d)){SAVE;lift_trap(c,0);return;}r0=(u32)(n/d);r2=(u32)(n%d);
#define IDIV64 s128 n=(s128)((u128)r2<<64|r0),d=(s64)b;if(!d||n/d!=(s64)(n/d)){SAVE;lift_trap(c,0);return;}r0=n/d;r2=n%d;
static inline u32 cvtt32(double v){return v>=-2147483648.0&&v<2147483648.0?(u32)(s32)v:0x80000000u;}
static inline u64 cvtt64(double v){return v>=-9223372036854775808.0&&v<9223372036854775808.0?(u64)(s64)v:0x8000000000000000ull;}
