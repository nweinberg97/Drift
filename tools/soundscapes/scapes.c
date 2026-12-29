// Reference implementation of Drift's focus soundscapes.
// Renders WAV previews; the Swift SoundGenerator mirrors this code.
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FS 44100.0
#define TAU 6.283185307179586

static uint64_t rng = 0x9E3779B97F4A7C15ULL;
static inline double rnd01(void) { // [0,1)
  rng ^= rng >> 12; rng ^= rng << 25; rng ^= rng >> 27;
  return (double)((rng * 0x2545F4914F6CDD1DULL) >> 11) / 9007199254740992.0;
}
static inline double white(void) { return rnd01() * 2.0 - 1.0; }

// ---------- primitives ----------
typedef struct { double y, a; } OnePole;
static void op_set(OnePole *f, double fc) { f->a = 1.0 - exp(-TAU * fc / FS); }
static inline double op_lp(OnePole *f, double x) { f->y += f->a * (x - f->y); return f->y; }
static inline double op_hp(OnePole *f, double x) { return x - op_lp(f, x); }

typedef struct { double b0, b1, b2, a1, a2, z1, z2; } Biquad;
static void bq_lowpass(Biquad *b, double fc, double q) {
  double w = TAU * fc / FS, c = cos(w), s = sin(w), al = s / (2 * q), a0 = 1 + al;
  b->b0 = (1 - c) / 2 / a0; b->b1 = (1 - c) / a0; b->b2 = (1 - c) / 2 / a0;
  b->a1 = -2 * c / a0; b->a2 = (1 - al) / a0;
}
static void bq_highpass(Biquad *b, double fc, double q) {
  double w = TAU * fc / FS, c = cos(w), s = sin(w), al = s / (2 * q), a0 = 1 + al;
  b->b0 = (1 + c) / 2 / a0; b->b1 = -(1 + c) / a0; b->b2 = (1 + c) / 2 / a0;
  b->a1 = -2 * c / a0; b->a2 = (1 - al) / a0;
}
static inline double bq(Biquad *b, double x) { // transposed direct form II
  double y = b->b0 * x + b->z1;
  b->z1 = b->b1 * x - b->a1 * y + b->z2;
  b->z2 = b->b2 * x - b->a2 * y;
  return y;
}

typedef struct { double p[7]; } Pink; // Paul Kellet
static inline double pink(Pink *k) {
  double w = white();
  k->p[0] = 0.99886 * k->p[0] + w * 0.0555179;
  k->p[1] = 0.99332 * k->p[1] + w * 0.0750759;
  k->p[2] = 0.96900 * k->p[2] + w * 0.1538520;
  k->p[3] = 0.86650 * k->p[3] + w * 0.3104856;
  k->p[4] = 0.55000 * k->p[4] + w * 0.5329522;
  k->p[5] = -0.7616 * k->p[5] - w * 0.0168980;
  double out = k->p[0] + k->p[1] + k->p[2] + k->p[3] + k->p[4] + k->p[5] + k->p[6] + w * 0.5362;
  k->p[6] = w * 0.115926;
  return out * 0.11;
}
typedef struct { double y; } Brown;
static inline double brown(Brown *b) { b->y = (b->y + 0.02 * white()) / 1.02; return b->y * 3.5; }

// Smooth random wander: cosine interpolation between random points.
typedef struct { double a, b, t, step; } Wander;
static void wander_init(Wander *w, double seconds) { w->a = rnd01(); w->b = rnd01(); w->t = 0; w->step = 1.0 / (seconds * FS); }
static inline double wander(Wander *w) { // 0..1
  w->t += w->step;
  if (w->t >= 1) { w->t -= 1; w->a = w->b; w->b = rnd01(); }
  double m = (1 - cos(w->t * M_PI)) * 0.5;
  return w->a + (w->b - w->a) * m;
}

// Freeverb-style reverb, mono in → stereo out.
#define NCOMB 4
#define NAP 2
static const int combLen[NCOMB] = {1116, 1188, 1277, 1356};
static const int apLen[NAP] = {556, 441};
#define SPREAD 23
typedef struct { float *buf; int len, idx; double store; } Comb;
typedef struct { float *buf; int len, idx; } AllPass;
typedef struct { Comb c[2][NCOMB]; AllPass a[2][NAP]; double feedback, damp; } Reverb;
static void rv_init(Reverb *r, double feedback, double damp) {
  r->feedback = feedback; r->damp = damp;
  for (int ch = 0; ch < 2; ch++) {
    for (int i = 0; i < NCOMB; i++) { int n = combLen[i] + ch * SPREAD; r->c[ch][i] = (Comb){calloc(n, sizeof(float)), n, 0, 0}; }
    for (int i = 0; i < NAP; i++) { int n = apLen[i] + ch * SPREAD; r->a[ch][i] = (AllPass){calloc(n, sizeof(float)), n, 0}; }
  }
}
static inline double rv_channel(Reverb *r, int ch, double in) {
  double out = 0;
  for (int i = 0; i < NCOMB; i++) {
    Comb *c = &r->c[ch][i];
    double y = c->buf[c->idx];
    c->store = y * (1 - r->damp) + c->store * r->damp;
    c->buf[c->idx] = (float)(in + c->store * r->feedback);
    if (++c->idx >= c->len) c->idx = 0;
    out += y;
  }
  for (int i = 0; i < NAP; i++) {
    AllPass *a = &r->a[ch][i];
    double b = a->buf[a->idx];
    a->buf[a->idx] = (float)(out + b * 0.5);
    out = b - out;
    if (++a->idx >= a->len) a->idx = 0;
  }
  return out;
}

// Short one-shot voices for drops and crackles.
#define NV 24
typedef struct { double amp, decay, freq, phase, glide, pan; int kind; OnePole hp; } Voice;
static Voice voices[NV];
static void voice_spawn(double amp, double tau, double freq, double glide, double pan, int kind, double hpHz) {
  for (int i = 0; i < NV; i++) if (voices[i].amp < 1e-4) {
    voices[i] = (Voice){amp, exp(-1.0 / (tau * FS)), freq, 0, glide, pan, kind, {0, 0}};
    op_set(&voices[i].hp, hpHz);
    return;
  }
}
static inline void voices_tick(double *l, double *r) {
  for (int i = 0; i < NV; i++) {
    Voice *v = &voices[i];
    if (v->amp < 1e-4) continue;
    double s;
    if (v->kind == 0) { // tonal drop: decaying sine, pitch rising
      s = sin(v->phase); v->phase += TAU * v->freq / FS; v->freq *= v->glide;
    } else {            // noise pop
      s = op_hp(&v->hp, white());
    }
    s *= v->amp; v->amp *= v->decay;
    *l += s * (1 - v->pan); *r += s * v->pan;
  }
}

// ---------- soundscapes ----------
typedef void (*Scape)(double *l, double *r);

// 1. Brown noise (Hush): deep and smooth. Two gentle low-pass stages take
// off the hiss that made it sound harsh; a little more gain keeps its level.
static Brown bnL, bnR; static OnePole bnLpL, bnLpR, bnLp2L, bnLp2R; static Wander bnW;
static void brown_init(void) { op_set(&bnLpL, 420); op_set(&bnLpR, 420); op_set(&bnLp2L, 520); op_set(&bnLp2R, 520); wander_init(&bnW, 19); }
static void brown_tick(double *l, double *r) {
  double a = brown(&bnL), b = brown(&bnR), g = 0.88 + 0.12 * wander(&bnW);
  double L = op_lp(&bnLp2L, op_lp(&bnLpL, a * 0.8 + b * 0.2)), R = op_lp(&bnLp2R, op_lp(&bnLpR, b * 0.8 + a * 0.2));
  *l = L * g * 1.55; *r = R * g * 1.55;
}

// 2. Rain: soft steady bed, close drops, distant rumble, a little room.
static Pink rnPL, rnPR; static Biquad rnHpL, rnHpR, rnLpL, rnLpR; static Brown rnB; static OnePole rnRum;
static Wander rnW; static Reverb rnRv;
static void rain_init(void) {
  bq_highpass(&rnHpL, 420, 0.6); bq_highpass(&rnHpR, 420, 0.6);
  bq_lowpass(&rnLpL, 6500, 0.6); bq_lowpass(&rnLpR, 6500, 0.6);
  op_set(&rnRum, 180); wander_init(&rnW, 13); rv_init(&rnRv, 0.80, 0.4);
}
static void rain_tick(double *l, double *r) {
  double intensity = 0.8 + 0.2 * wander(&rnW);
  double L = bq(&rnLpL, bq(&rnHpL, pink(&rnPL))) * intensity * 1.1;
  double R = bq(&rnLpR, bq(&rnHpR, pink(&rnPR))) * intensity * 1.1;
  double rum = op_lp(&rnRum, brown(&rnB)) * 0.22;
  if (rnd01() < 55.0 * intensity / FS) {
    double u = rnd01();
    voice_spawn(0.02 + 0.12 * u * u * u, 0.0025 + 0.004 * rnd01(), 1900 + 2600 * rnd01(), 1.00004, rnd01(), 0, 0);
  }
  double dl = 0, dr = 0; voices_tick(&dl, &dr);
  double wetIn = (L + R) * 0.5 + (dl + dr) * 0.5;
  double wl = rv_channel(&rnRv, 0, wetIn * 0.015), wr = rv_channel(&rnRv, 1, wetIn * 0.015);
  *l = L + rum + dl + wl; *r = R + rum + dr + wr;
}

// 3. Ocean: waves that swell and pull back, slightly out of step left/right.
typedef struct { double phase, period; } Wave;
static Wave ocW[2]; static Brown ocB[2]; static Pink ocP[2]; static Biquad ocLp[2]; static OnePole ocFoamHp[2];
static Reverb ocRv; static int ocCount;
static double wave_env(Wave *w) {
  w->phase += 1.0 / (w->period * FS);
  if (w->phase >= 1) { w->phase -= 1; w->period = 8.5 + 4.5 * rnd01(); }
  double p = w->phase, e;
  if (p < 0.38) { double x = p / 0.38; e = x * x * (3 - 2 * x); }
  else e = exp(-(p - 0.38) * 4.2);
  return e;
}
static void ocean_init(void) {
  ocW[0] = (Wave){0.0, 10.5}; ocW[1] = (Wave){0.55, 11.7};
  for (int c = 0; c < 2; c++) { bq_lowpass(&ocLp[c], 400, 0.5); op_set(&ocFoamHp[c], 2500); }
  rv_init(&ocRv, 0.78, 0.5); ocCount = 0;
}
static void ocean_tick(double *l, double *r) {
  double out[2];
  for (int c = 0; c < 2; c++) {
    double e = wave_env(&ocW[c]);
    if ((ocCount & 31) == 0) bq_lowpass(&ocLp[c], 260 + 2400 * pow(e, 1.6), 0.55);
    double src = 0.65 * brown(&ocB[c]) + 0.5 * pink(&ocP[c]);
    double body = bq(&ocLp[c], src) * (0.14 + 0.86 * e);
    double foam = op_hp(&ocFoamHp[c], white()) * e * e * e * 0.05;
    out[c] = (body + foam) * 1.15;
  }
  ocCount++;
  double wl = rv_channel(&ocRv, 0, (out[0] + out[1]) * 0.012), wr = rv_channel(&ocRv, 1, (out[0] + out[1]) * 0.012);
  *l = out[0] * 0.85 + out[1] * 0.15 + wl; *r = out[1] * 0.85 + out[0] * 0.15 + wr;
}

// 4. Fireplace: low roar, flicker, and crackles that come in little clusters.
static Brown fpB, fpB2; static OnePole fpLp, fpLp2, fpHissHp; static Pink fpFlameP; static Biquad fpFlameHp, fpFlameLp; static Pink fpP; static Wander fpFlick; static Reverb fpRv;
static int fpCluster; static double fpClusterGap;
static void fire_init(void) { op_set(&fpLp, 420); op_set(&fpLp2, 420); op_set(&fpHissHp, 3500); bq_highpass(&fpFlameHp, 350, 0.7); bq_lowpass(&fpFlameLp, 1400, 0.7); wander_init(&fpFlick, 1.7); rv_init(&fpRv, 0.70, 0.5); fpCluster = 0; fpClusterGap = 0; }
static void fire_tick(double *l, double *r) {
  double flick = 0.8 + 0.2 * wander(&fpFlick);
  double roarL = op_lp(&fpLp, brown(&fpB)) * 0.35 * flick, roarR = op_lp(&fpLp2, brown(&fpB2)) * 0.35 * flick;
  double flame = bq(&fpFlameLp, bq(&fpFlameHp, pink(&fpFlameP))) * 0.55 * flick * flick;
  double hiss = op_hp(&fpHissHp, pink(&fpP)) * 0.08 * flick;
  if (fpCluster > 0) {
    fpClusterGap -= 1;
    if (fpClusterGap <= 0) {
      double u = rnd01();
      voice_spawn(0.12 + 0.55 * u * u * u, 0.0006 + 0.003 * rnd01(), 0, 1, 0.2 + 0.6 * rnd01(), 1, 900 + 2500 * rnd01());
      fpCluster--; fpClusterGap = (0.004 + 0.03 * rnd01()) * FS;
    }
  } else if (rnd01() < 3.4 / FS) {
    fpCluster = 1 + (int)(rnd01() * rnd01() * 6); fpClusterGap = 0;
  } else if (rnd01() < 9.0 / FS) {
    voice_spawn(0.05 + 0.14 * rnd01(), 0.0005 + 0.0015 * rnd01(), 0, 1, rnd01(), 1, 2500);
  }
  double cl = 0, cr = 0; voices_tick(&cl, &cr);
  double wl = rv_channel(&fpRv, 0, (cl + cr) * 0.02), wr = rv_channel(&fpRv, 1, (cl + cr) * 0.02);
  *l = roarL + flame + hiss + cl + wl; *r = roarR + flame + hiss + cr + wr;
}

// Transparent below 0.7, rounds peaks off smoothly above (never exceeds 1).
static inline double softclip(double x) {
  double a = fabs(x);
  if (a <= 0.7) return x;
  double y = 0.7 + 0.3 * tanh((a - 0.7) / 0.3);
  return x < 0 ? -y : y;
}


// ---------- shared note voices (keys, bells, bass) ----------
#define NN 32
typedef struct { double f, ph, mph, tph, amp, decay, idx, idxDecay, tIdx, tDecay, pan, att, attStep; int kind; } Note;
static Note notes[NN];
static void note_on(int kind, double f, double vel, double pan) {
  int slot = 0; double quiet = 1e9;
  for (int i = 0; i < NN; i++) { if (notes[i].amp < quiet) { quiet = notes[i].amp; slot = i; } }
  Note n; memset(&n, 0, sizeof n);
  n.kind = kind; n.f = f; n.amp = vel; n.pan = pan; n.att = 0;
  if (kind == 0) {        // electric piano (FM): warm body + short tine
    n.decay = exp(-1.0 / (1.7 * FS)); n.idx = 1.3; n.idxDecay = exp(-1.0 / (0.35 * FS));
    n.tIdx = 0.35; n.tDecay = exp(-1.0 / (0.04 * FS)); n.attStep = 1.0 / (0.004 * FS);
  } else if (kind == 1) { // bell / soft mallet
    n.decay = exp(-1.0 / (2.6 * FS)); n.attStep = 1.0 / (0.008 * FS);
  } else {                // bass
    n.decay = exp(-1.0 / (0.55 * FS)); n.attStep = 1.0 / (0.006 * FS);
  }
  notes[slot] = n;
}
static inline void notes_tick(double wow, double *l, double *r) {
  for (int i = 0; i < NN; i++) {
    Note *n = &notes[i];
    if (n->amp < 1e-5) continue;
    if (n->att < 1) { n->att += n->attStep; if (n->att > 1) n->att = 1; }
    double f = n->f * wow, s;
    if (n->kind == 0) {
      s = sin(n->ph + n->idx * sin(n->mph) + n->tIdx * sin(n->tph));
      n->mph += TAU * f / FS; n->tph += TAU * f * 14.0 / FS;
      n->idx *= n->idxDecay; n->tIdx *= n->tDecay;
    } else if (n->kind == 1) {
      s = sin(n->ph) + 0.28 * sin(2.0 * n->ph) * n->amp + 0.08 * sin(3.01 * n->ph) * n->amp;
    } else {
      s = sin(n->ph) + 0.18 * sin(2 * n->ph);
    }
    n->ph += TAU * f / FS;
    if (n->ph > 1e6) { n->ph = fmod(n->ph, TAU); n->mph = fmod(n->mph, TAU); n->tph = fmod(n->tph, TAU); }
    s *= n->amp * n->att;
    n->amp *= n->decay;
    *l += s * (1 - n->pan); *r += s * n->pan;
  }
}

// 6. Lo-fi: a slow, swung beat with jazzy electric-piano chords, bass and vinyl.
static const double lfChords[4][4] = {
  {174.61, 220.00, 261.63, 329.63}, // Fmaj7
  {164.81, 196.00, 246.94, 293.66}, // Em7
  {146.83, 174.61, 220.00, 261.63}, // Dm7
  {130.81, 164.81, 196.00, 246.94}, // Cmaj7
};
static const double lfBass[4] = {87.31, 82.41, 73.42, 65.41};
static double lfT, lfNext; static int lfStep;
static double kAmp, kPh, kF, sAmp, sPh, hAmp; static OnePole sHp, hHp, vHp; static Biquad lfLp[2]; static Reverb lfRv; static double lfWowPh; static Pink lfP;
static void lofi_init(void) {
  lfT = 0; lfNext = 0; lfStep = 0; kAmp = sAmp = hAmp = 0; kPh = sPh = 0; kF = 50; lfWowPh = 0;
  op_set(&sHp, 1200); op_set(&hHp, 7000); op_set(&vHp, 3000);
  bq_lowpass(&lfLp[0], 5200, 0.7); bq_lowpass(&lfLp[1], 5200, 0.7);
  rv_init(&lfRv, 0.76, 0.5); memset(notes, 0, sizeof notes);
}
static void lofi_step(int step) {
  int bar = (step / 16) % 4, k = step % 16;
  double hum = 0.9 + 0.2 * rnd01();
  if (k == 0 || k == 7 || k == 10) { kAmp = (k == 0 ? 0.42 : 0.28) * hum; kF = 115; }
  if (k == 4 || k == 12) sAmp = 0.30 * hum;
  if (k % 2 == 0) hAmp = (k % 4 == 0 ? 0.20 : 0.13) * hum;
  if (k == 15 && rnd01() < 0.5) hAmp = 0.06;
  if (k == 0 || k == 10) {
    double vel = (k == 0 ? 0.30 : 0.17) * hum;
    for (int v = 0; v < 4; v++) note_on(0, lfChords[bar][v], vel * (v == 0 ? 0.8 : 1.0), 0.2 + 0.2 * v);
  }
  if (k == 0 || k == 8) note_on(2, lfBass[bar], 0.17 * hum, 0.5);
  if (k == 14) note_on(2, lfBass[bar] * 1.5, 0.11 * hum, 0.5);
}
static void lofi_tick(double *l, double *r) {
  const double s16 = 60.0 / 74.0 / 4.0, swing = 0.6;
  lfT += 1.0 / FS;
  while (lfT >= lfNext) { lofi_step(lfStep); lfNext += s16 * 2 * (lfStep % 2 == 0 ? swing : 1 - swing); lfStep++; }
  lfWowPh += TAU * 0.45 / FS;
  double wow = 1 + 0.0025 * sin(lfWowPh);
  double nl = 0, nr = 0; notes_tick(wow, &nl, &nr);
  // drums
  double kick = sin(kPh) * kAmp; kPh += TAU * kF / FS; kF = 48 + (kF - 48) * 0.9993; kAmp *= exp(-1.0 / (0.22 * FS));
  double sn = (op_hp(&sHp, white()) * 0.7 + sin(sPh) * 0.4) * sAmp; sPh += TAU * 185 / FS; sAmp *= exp(-1.0 / (0.12 * FS));
  double hat = op_hp(&hHp, white()) * hAmp; hAmp *= exp(-1.0 / (0.028 * FS));
  double drums = kick + sn * 0.8;
  double L = nl + drums + hat * 0.45, R = nr + drums + hat * 1.0;
  double wl = rv_channel(&lfRv, 0, (nl + nr + sn) * 0.012), wr = rv_channel(&lfRv, 1, (nl + nr + sn) * 0.012);
  L = bq(&lfLp[0], L + wl); R = bq(&lfLp[1], R + wr);
  L = tanh(L * 1.4) / 1.4; R = tanh(R * 1.4) / 1.4;
  // vinyl: soft hiss and the odd pop
  double hiss = op_hp(&vHp, pink(&lfP)) * 0.018;
  double pop = rnd01() < 7.0 / FS ? (white() * 0.12) : 0;
  *l = L + hiss + pop; *r = R + hiss + pop;
}

// Levels and reverb sends for the music scapes, set from renders (see README).
#ifndef LN_SEND
#define LN_SEND 0.0148
#define LN_LEVEL 0.35
#define CF_SEND 0.020
#define CF_LEVEL 0.39
#define SP_SEND 0.023
#define SP_LEVEL 0.60
#define GT_SEND 0.0145
#define GT_LEVEL 1.2
#define BB_SEND 0.05
#define BB_BROWN 0.69
#define BB_LEVEL_FOCUS 0.60
#define BB_LEVEL_CALM 0.94
#define BB_LEVEL_DEEP 0.87
#endif

// ---------- music: shared pieces ----------
static inline double mtof(double m) { return 440.0 * pow(2.0, (m - 69.0) / 12.0); }
static inline double hum(void) { return 0.9 + 0.2 * rnd01(); }
static inline double decay_for(double seconds) { return exp(-1.0 / (seconds * FS)); }
static void bq_bandpass(Biquad *b, double fc, double q) { // peak gain 1 at fc
  double w = TAU * fc / FS, c = cos(w), s = sin(w), al = s / (2 * q), a0 = 1 + al;
  b->b0 = al / a0; b->b1 = 0; b->b2 = -al / a0; b->a1 = -2 * c / a0; b->a2 = (1 - al) / a0;
}

// Felt piano: inharmonic partials that fade high-first, the lowest three
// doubled by a second string a hair out of tune, and a soft hammer thump.
// Each partial is a rotating phasor, so a note costs no sin() per sample.
#define NPV 20
#define NPP 11
typedef struct { int m, wait; double lvl, lvlDecay, att, attStep, hold, rel, relDecay, thump, thumpDecay, pan; OnePole thumpLp; } PianoVoice;
static PianoVoice pv[NPV];
static double pRe[NPV * NPP], pIm[NPV * NPP], pC[NPV * NPP], pS[NPV * NPP];
static void piano_clear(void) { for (int i = 0; i < NPV; i++) pv[i].lvl = 0; }
static void piano_on(double f, double vel, double dur, double pan, double delay) {
  int slot = 0; double quiet = 1e9;
  for (int i = 0; i < NPV; i++) { double q = pv[i].lvl * pv[i].rel; if (q < quiet) { quiet = q; slot = i; } }
  PianoVoice *v = &pv[slot];
  double k = pow(220.0 / (f > 110 ? f : 110), 0.35);
  int m = 0;
  for (int n = 1; n <= 8; n++) {
    double fn = n * f * sqrt(1 + 0.00035 * n * n);
    if (fn > 7000) break;
    double a = pow(vel, 0.6 + 0.15 * n) / pow(n, 1.35);
    double r = exp(-1.0 / (3.2 / (1 + 0.55 * (n - 1)) * k * FS));
    int strings = n <= 3 ? 2 : 1;
    for (int s = 0; s < strings; s++) {
      double det = strings == 1 ? 1.0 : (s == 0 ? 0.9997 : 1.0003);
      double w = TAU * fn * det / FS, ph = rnd01() * TAU;
      int j = slot * NPP + m;
      pRe[j] = a / strings * cos(ph); pIm[j] = a / strings * sin(ph);
      pC[j] = r * cos(w); pS[j] = r * sin(w);
      m++;
    }
  }
  v->m = m; v->wait = (int)(delay * FS);
  v->lvl = pow(vel, 0.75); v->lvlDecay = exp(-1.0 / (3.2 * k * FS));
  v->att = 0; v->attStep = 1.0 / (0.006 * FS);
  v->hold = dur * FS; v->rel = 1; v->relDecay = decay_for(0.15);
  v->thump = 0.25 * vel; v->thumpDecay = decay_for(0.012);
  v->thumpLp.y = 0; op_set(&v->thumpLp, 600);
  v->pan = pan;
}
static inline void piano_tick(double *l, double *r) {
  for (int i = 0; i < NPV; i++) {
    PianoVoice *v = &pv[i];
    if (v->lvl * v->rel < 1e-4) continue;
    if (v->wait > 0) { v->wait--; continue; }
    double out = 0;
    for (int k = i * NPP, e = i * NPP + v->m; k < e; k++) {
      double re = pRe[k] * pC[k] - pIm[k] * pS[k];
      pIm[k] = pRe[k] * pS[k] + pIm[k] * pC[k];
      pRe[k] = re;
      out += pIm[k];
    }
    if (v->att < 1) { v->att += v->attStep; if (v->att > 1) v->att = 1; }
    double th = op_lp(&v->thumpLp, white()) * v->thump;
    v->thump *= v->thumpDecay;
    if (v->hold > 0) v->hold -= 1; else v->rel *= v->relDecay;
    v->lvl *= v->lvlDecay;
    double s = (out + th) * v->att * v->rel * 0.55;
    *l += s * (1 - v->pan) * 2; *r += s * v->pan * 2;
  }
}

// Electric piano (FM): a warm body whose brightness falls away, a short
// bell-like tine on top, and a slow tremolo shared by every note.
#define NEP 16
typedef struct { int wait; double f, ph, tph, amp, decay, idx, idxDecay, tine, tineDecay, att, attStep, hold, rel, relDecay, pan, send; } EPVoice;
static EPVoice ep[NEP];
static void ep_clear(void) { for (int i = 0; i < NEP; i++) ep[i].amp = 0; }
static void ep_on(double f, double vel, double dur, double pan, double send, double delay) {
  int slot = 0; double quiet = 1e9;
  for (int i = 0; i < NEP; i++) { double q = ep[i].amp * ep[i].rel; if (q < quiet) { quiet = q; slot = i; } }
  EPVoice *v = &ep[slot];
  memset(v, 0, sizeof *v);
  v->f = f; v->amp = vel; v->decay = decay_for(2.4);
  v->idx = 0.9 + 1.1 * vel; v->idxDecay = decay_for(0.4);
  v->tine = 0.22 * vel; v->tineDecay = decay_for(0.05);
  v->attStep = 1.0 / (0.004 * FS); v->hold = dur * FS; v->rel = 1; v->relDecay = decay_for(0.12);
  v->pan = pan; v->send = send; v->wait = (int)(delay * FS);
}
static inline void ep_tick(double wow, double trem, double *l, double *r, double *sendL, double *sendR) {
  for (int i = 0; i < NEP; i++) {
    EPVoice *v = &ep[i];
    if (v->amp * v->rel < 1e-4) continue;
    if (v->wait > 0) { v->wait--; continue; }
    double f = v->f * wow;
    double s = sin(v->ph + (v->idx + 0.15) * sin(v->ph));
    if (v->tine > 1e-4) {
      s += v->tine * sin(v->tph);
      v->tph += TAU * f * 14.02 / FS; if (v->tph > TAU) v->tph -= TAU;
      v->tine *= v->tineDecay;
    }
    v->ph += TAU * f / FS; if (v->ph > TAU) v->ph -= TAU;
    if (v->att < 1) { v->att += v->attStep; if (v->att > 1) v->att = 1; }
    v->idx *= v->idxDecay;
    if (v->hold > 0) v->hold -= 1; else v->rel *= v->relDecay;
    s *= v->amp * v->att * v->rel * trem;
    v->amp *= v->decay;
    double sl = s * (1 - v->pan) * 2, sr = s * v->pan * 2;
    *l += sl; *r += sr; *sendL += sl * v->send; *sendR += sr * v->send;
  }
}

// Bass: kind 0 is a round sub; kind 1 an upright, thumpier, its overtones
// fading fast.
#define NBV 4
typedef struct { double f, ph, amp, decay, h2, h2Decay, h3, h3Decay, att, attStep, hold, rel, relDecay, pan; } BassVoice;
static BassVoice bv[NBV];
static void bass_clear(void) { for (int i = 0; i < NBV; i++) bv[i].amp = 0; }
static void bass_on(int kind, double f, double vel, double dur, double pan) {
  int slot = 0; double quiet = 1e9;
  for (int i = 0; i < NBV; i++) { double q = bv[i].amp * bv[i].rel; if (q < quiet) { quiet = q; slot = i; } }
  BassVoice *v = &bv[slot];
  memset(v, 0, sizeof *v);
  v->f = f; v->amp = vel; v->hold = dur * FS; v->rel = 1; v->pan = pan;
  if (kind == 0) {
    v->decay = decay_for(1.2); v->h2 = 0.12; v->h2Decay = 1; v->h3 = 0; v->h3Decay = 1;
    v->attStep = 1.0 / (0.01 * FS); v->relDecay = decay_for(0.06);
  } else {
    v->decay = decay_for(0.6); v->h2 = 0.35; v->h2Decay = decay_for(0.15); v->h3 = 0.1; v->h3Decay = decay_for(0.08);
    v->attStep = 1.0 / (0.008 * FS); v->relDecay = decay_for(0.05);
  }
}
static inline void bass_tick(double *l, double *r) {
  for (int i = 0; i < NBV; i++) {
    BassVoice *v = &bv[i];
    if (v->amp * v->rel < 1e-4) continue;
    double s = sin(v->ph) + v->h2 * sin(2 * v->ph) + v->h3 * sin(3 * v->ph);
    v->ph += TAU * v->f / FS; if (v->ph > TAU) v->ph -= TAU;
    if (v->att < 1) { v->att += v->attStep; if (v->att > 1) v->att = 1; }
    if (v->hold > 0) v->hold -= 1; else v->rel *= v->relDecay;
    s *= v->amp * v->att * v->rel;
    v->amp *= v->decay; v->h2 *= v->h2Decay; v->h3 *= v->h3Decay;
    *l += s * (1 - v->pan) * 2; *r += s * v->pan * 2;
  }
}

// Plucked strings (Karplus-Strong, tuned with an all-pass). The loop starts
// as the string's shape at the moment it's let go: a soft triangle peaked
// where the finger was, a little texture, rounded off so it sounds like a
// fingertip rather than a pick.
#define NKS 12
#define KSN 2048
static float ksBuf[NKS * KSN];
typedef struct { int n, w, str, wait; double f, C, g, ap1, lp1, lvl, lvlDecay, rel, relDecay, att, attStep, pan; } KSVoice;
static KSVoice ks[NKS];
static void ks_clear(void) { for (int i = 0; i < NKS; i++) { ks[i].lvl = 0; ks[i].str = -1; } }
static void ks_pluck(int str, double f, double vel, double bright, double t60, double pan, double delay) {
  // the finger that plucks a string stops what it was still playing
  for (int i = 0; i < NKS; i++) if (ks[i].str == str && ks[i].lvl * ks[i].rel >= 1e-4) ks[i].relDecay = decay_for(0.05);
  int slot = 0; double quiet = 1e9;
  for (int i = 0; i < NKS; i++) { double q = ks[i].lvl * ks[i].rel; if (q < quiet) { quiet = q; slot = i; } }
  KSVoice *v = &ks[slot];
  double D = FS / f;
  int n = (int)floor(D - 0.5 - 0.1);
  if (n > KSN - 2) n = KSN - 2;
  double d = D - 0.5 - n; // what the all-pass adds, 0.1 to 1.1 samples
  v->n = n; v->w = n; v->str = str; v->f = f; v->wait = (int)(delay * FS);
  v->C = (1 - d) / (1 + d); v->ap1 = 0; v->lp1 = 0;
  // loop gain for this decay time (the averaging filter loses cos(pi f/fs) a lap)
  v->g = pow(10.0, -3.0 / (f * t60)) / cos(M_PI * f / FS);
  if (v->g > 0.9995) v->g = 0.9995;
  v->lvl = vel; v->lvlDecay = pow(10.0, -3.0 / (t60 * FS)); v->rel = 1; v->relDecay = 1; v->pan = pan;
  v->att = 0; v->attStep = 1.0 / (0.004 * FS); // the soft give of a fingertip
  float *b = &ksBuf[slot * KSN];
  double beta = 0.13 + 0.1 * rnd01(), nz = 0;
  for (int i = 0; i < n; i++) {
    double x = (double)i / n;
    double tri = x < beta ? x / beta : (1 - x) / (1 - beta);
    nz += 0.35 * (white() - nz);
    b[i] = (float)(tri * 0.8 + nz * 0.5 * (0.5 - 0.5 * cos(TAU * x)));
  }
  b[KSN - 1] = 0;
  // round it off: two one-poles, run a lap first so the end meets the start
  double a = 1 - exp(-TAU * (700 + 2600 * bright) / FS), y1 = 0, y2 = 0, mean = 0;
  for (int i = 0; i < n; i++) { y1 += a * (b[i] - y1); y2 += a * (y1 - y2); }
  for (int i = 0; i < n; i++) { y1 += a * (b[i] - y1); y2 += a * (y1 - y2); b[i] = (float)y2; mean += y2; }
  mean /= n;
  for (int i = 0; i < n; i++) b[i] = (float)((b[i] - mean) * vel);
}
static inline void ks_tick(double *l, double *r) {
  for (int i = 0; i < NKS; i++) {
    KSVoice *v = &ks[i];
    if (v->lvl * v->rel < 1e-4) continue;
    if (v->wait > 0) { v->wait--; continue; }
    float *b = &ksBuf[i * KSN];
    double x0 = b[(v->w - v->n) & (KSN - 1)], x1 = b[(v->w - v->n - 1) & (KSN - 1)];
    double lp = v->g * 0.5 * (x0 + x1);
    double ap = v->C * lp + v->lp1 - v->C * v->ap1;
    v->lp1 = lp; v->ap1 = ap;
    b[v->w] = (float)ap;
    v->w = (v->w + 1) & (KSN - 1);
    v->rel *= v->relDecay; v->lvl *= v->lvlDecay;
    if (v->att < 1) { v->att += v->attStep; if (v->att > 1) v->att = 1; }
    double s = x0 * v->rel * v->att;
    *l += s * (1 - v->pan) * 2; *r += s * v->pan * 2;
  }
}

// A soft pad: four chord tones, each a detuned pair, that crossfades to the
// next chord instead of gliding.
#define CPV 4
typedef struct { double f[2][CPV], ph[2][CPV][2], g[2], tgt[2], step; int cur; Biquad lp; } ChordPad;
static void cp_init(ChordPad *p, double fade, double lpHz) {
  memset(p, 0, sizeof *p); p->step = 1.0 / (fade * FS); bq_lowpass(&p->lp, lpHz, 0.6);
}
static void cp_set(ChordPad *p, const int *notes) {
  int nxt = 1 - p->cur;
  for (int v = 0; v < CPV; v++) {
    p->f[nxt][v] = mtof(notes[v]);
    p->ph[nxt][v][0] = rnd01() * TAU;
    p->ph[nxt][v][1] = rnd01() * TAU;
  }
  p->tgt[p->cur] = 0; p->tgt[nxt] = 1; p->cur = nxt;
}
static inline double cp_tick(ChordPad *p) {
  double sum = 0;
  for (int L = 0; L < 2; L++) {
    if (p->g[L] < p->tgt[L]) { p->g[L] += p->step; if (p->g[L] > p->tgt[L]) p->g[L] = p->tgt[L]; }
    else if (p->g[L] > p->tgt[L]) { p->g[L] -= p->step; if (p->g[L] < p->tgt[L]) p->g[L] = p->tgt[L]; }
    if (p->g[L] <= 0) continue;
    double s = 0;
    for (int v = 0; v < CPV; v++) for (int d = 0; d < 2; d++) {
      p->ph[L][v][d] += TAU * p->f[L][v] * (d == 0 ? 0.997 : 1.003) / FS;
      if (p->ph[L][v][d] > TAU) p->ph[L][v][d] -= TAU;
      double ph = p->ph[L][v][d];
      s += sin(ph) + 0.2 * sin(2 * ph);
    }
    sum += s * sin(p->g[L] * M_PI / 2);
  }
  return bq(&p->lp, sum);
}

// Drums, softly: a falling-sine kick, a snare of filtered noise with a short
// body tone, brushes that swell in, and a closed hat.
typedef struct {
  double kAmp, kPh, kF, kClick, sAmp, sTone, sPh, hAmp, hDecay, bAmp[4], bAtt[4];
  double kFall, kDecay, clickDecay, sDecay, toneDecay, bDecay; int bNext;
  Biquad sHp, sLp, sOut, hHp, bHp, bLp; OnePole clickLp;
} Kit;
static void kit_init(Kit *k) {
  memset(k, 0, sizeof *k);
  k->kF = 46; k->hDecay = decay_for(0.03);
  k->kFall = decay_for(0.035); k->kDecay = decay_for(0.22); k->clickDecay = decay_for(0.002);
  k->sDecay = decay_for(0.11); k->toneDecay = decay_for(0.05); k->bDecay = decay_for(0.16);
  bq_highpass(&k->sHp, 900, 0.7); bq_lowpass(&k->sLp, 5500, 0.7); bq_lowpass(&k->sOut, 4200, 0.7);
  bq_highpass(&k->hHp, 7000, 0.7); bq_highpass(&k->bHp, 1500, 0.7); bq_lowpass(&k->bLp, 6000, 0.7);
  op_set(&k->clickLp, 3000);
}
static void kit_kick(Kit *k, double vel) { k->kAmp = vel; k->kF = 116; k->kClick = 0.15 * vel; }
static void kit_snare(Kit *k, double vel) { k->sAmp = vel; k->sTone = 0.5 * vel; }
static void kit_hat(Kit *k, double vel, double tau) { k->hAmp = vel; k->hDecay = decay_for(tau); }
static void kit_brush(Kit *k, double vel) { int i = k->bNext; k->bNext = (k->bNext + 1) % 4; k->bAmp[i] = vel * 0.8; k->bAtt[i] = 0; }
static inline void kit_tick(Kit *k, double *drums, double *hats) {
  double kick = sin(k->kPh) * k->kAmp + op_lp(&k->clickLp, white() * 1.7) * k->kClick;
  k->kPh += TAU * k->kF / FS; if (k->kPh > TAU) k->kPh -= TAU;
  k->kF = 46 + (k->kF - 46) * k->kFall; k->kAmp *= k->kDecay; k->kClick *= k->clickDecay;
  double sn = bq(&k->sLp, bq(&k->sHp, white() * 1.7)) * k->sAmp + sin(k->sPh) * k->sTone;
  sn = bq(&k->sOut, sn);
  k->sPh += TAU * 185 / FS; if (k->sPh > TAU) k->sPh -= TAU;
  k->sAmp *= k->sDecay; k->sTone *= k->toneDecay;
  double env = 0;
  for (int i = 0; i < 4; i++) {
    if (k->bAtt[i] < 1) { k->bAtt[i] += 1.0 / (0.012 * FS); if (k->bAtt[i] > 1) k->bAtt[i] = 1; }
    env += k->bAmp[i] * k->bAtt[i];
    k->bAmp[i] *= k->bDecay;
  }
  double brush = bq(&k->bLp, bq(&k->bHp, white() * 1.7)) * env;
  *hats = bq(&k->hHp, white() * 1.7) * k->hAmp;
  k->hAmp *= k->hDecay;
  *drums = kick + sn + brush;
}

// A ping-pong echo whose repeats darken.
#define ECHO_N 65536
static float echoBuf[2 * ECHO_N]; static int echoW; static OnePole echoLp[2];
static void echo_clear(void) { memset(echoBuf, 0, sizeof echoBuf); echoW = 0; op_set(&echoLp[0], 3000); op_set(&echoLp[1], 3000); echoLp[0].y = echoLp[1].y = 0; }
static inline void echo_run(double inL, double inR, int delay, double fb, double *outL, double *outR) {
  int rd = (echoW - delay) & (ECHO_N - 1);
  double dl = echoBuf[rd], dr = echoBuf[ECHO_N + rd];
  echoBuf[echoW] = (float)(inL + op_lp(&echoLp[0], dr) * fb);
  echoBuf[ECHO_N + echoW] = (float)(inR + op_lp(&echoLp[1], dl) * fb);
  echoW = (echoW + 1) & (ECHO_N - 1);
  *outL = dl; *outR = dr;
}

// Vinyl: a soft hiss and the odd pop.
typedef struct { Biquad lp, hp; OnePole popLp; } Vinyl;
static void vinyl_init(Vinyl *v) { memset(v, 0, sizeof *v); bq_lowpass(&v->lp, 6000, 0.7); bq_highpass(&v->hp, 300, 0.7); op_set(&v->popLp, 4000); }
static inline double vinyl_tick(Vinyl *v, double level) {
  double hiss = bq(&v->hp, bq(&v->lp, white() * 1.7)) * level;
  double pop = 0;
  if (rnd01() < 5.0 / FS) { double a = 0.05 + 0.2 * rnd01(); pop = rnd01() < 0.5 ? -a : a; }
  return hiss + op_lp(&v->popLp, pop);
}

// 6. Late night: dusky electric-piano chords, a lazy melody with an echo,
// a soft swung beat, a little tape wobble and vinyl.
static const int lnProg[4][5] = {{55, 59, 62, 66, 69}, {54, 57, 61, 64, 71}, {52, 55, 59, 62, 66}, {57, 61, 64, 66, 67}};
static const int lnRoot[4] = {43, 42, 40, 45};
static const int lnPenta[6] = {74, 76, 78, 81, 83, 86};
static double lnT, lnNext, lnWow[2], lnTrem; static int lnStep;
static Kit lnKit; static Reverb lnRv; static Biquad lnBassLp[2], lnDrumLp, lnOut[2]; static Vinyl lnVinyl;
static void late_init(void) {
  lnT = 0; lnNext = 0; lnStep = 0; lnWow[0] = lnWow[1] = 0; lnTrem = 0;
  ep_clear(); bass_clear(); echo_clear(); kit_init(&lnKit); rv_init(&lnRv, 0.86, 0.45); vinyl_init(&lnVinyl);
  bq_lowpass(&lnBassLp[0], 300, 0.7); bq_lowpass(&lnBassLp[1], 300, 0.7); bq_lowpass(&lnDrumLp, 5000, 0.7);
  bq_lowpass(&lnOut[0], 7200, 0.7); bq_lowpass(&lnOut[1], 7200, 0.7);
}
static void late_step(int step) {
  int bar = step / 16, k = step % 16, c = bar % 4;
  const double beat = 60.0 / 72.0;
  if (k == 0) for (int v = 0; v < 5; v++) ep_on(mtof(lnProg[c][v]), 0.32 * hum(), 2 * beat, 0.3 + 0.1 * v, 0, 0.012 * v);
  if (k == 10 && bar % 2 == 1) for (int v = 0; v < 5; v++) ep_on(mtof(lnProg[c][v]), 0.18 * hum(), beat, 0.3 + 0.1 * v, 0, 0.01 * v);
  if ((k == 6 || k == 9 || k == 14) && rnd01() < 0.45) {
    int i = (int)(rnd01() * 6); if (i > 5) i = 5;
    double vel = 0.2 * hum(), pan = 0.3 + 0.4 * rnd01();
    ep_on(mtof(lnPenta[i]), vel, 0.6 * beat, pan, 1, 0);
  }
  if (k == 0) bass_on(0, mtof(lnRoot[c]), 0.55, 2.5 * beat, 0.5);
  if (k == 11) bass_on(0, mtof(lnRoot[c] + 7), 0.35, 0.8 * beat, 0.5);
  if (bar < 2) return; // the beat comes in after two bars
  if (k == 0 || k == 7 || k == 10) kit_kick(&lnKit, (k == 0 ? 0.8 : 0.55) * hum());
  if (k == 4 || k == 12) kit_snare(&lnKit, 0.42 * hum());
  if (k % 2 == 0) kit_hat(&lnKit, (k % 4 == 0 ? 0.16 : 0.1) * hum(), 0.03);
}
static void late_tick(double *l, double *r) {
  const double s16 = 60.0 / 72.0 / 4.0, swing = 0.58;
  lnT += 1.0 / FS;
  while (lnT >= lnNext) { late_step(lnStep); lnNext += s16 * 2 * (lnStep % 2 == 0 ? swing : 1 - swing); lnStep++; }
  lnWow[0] += TAU * 0.5 / FS; if (lnWow[0] > TAU) lnWow[0] -= TAU;
  lnWow[1] += TAU * 7.1 / FS; if (lnWow[1] > TAU) lnWow[1] -= TAU;
  lnTrem += TAU * 4.3 / FS; if (lnTrem > TAU) lnTrem -= TAU;
  double wow = 1 + 0.0006 * sin(lnWow[0]) + 0.0009 * sin(lnWow[1]);
  double kl = 0, kr = 0, el = 0, er = 0;
  ep_tick(wow, 1 + 0.06 * sin(lnTrem), &kl, &kr, &el, &er);
  double dl, dr;
  echo_run(el * 0.35, er * 0.35, 27562, 0.4, &dl, &dr); // three sixteenths at 72 bpm
  kl += dl; kr += dr;
  double wl = rv_channel(&lnRv, 0, (kl + kr) * LN_SEND), wr = rv_channel(&lnRv, 1, (kl + kr) * LN_SEND);
  double bl = 0, br = 0; bass_tick(&bl, &br);
  double drums, hats; kit_tick(&lnKit, &drums, &hats);
  drums = bq(&lnDrumLp, drums) * 0.75;
  double vin = vinyl_tick(&lnVinyl, 0.010);
  double L = (kl + wl) * 0.9 + bq(&lnBassLp[0], bl) * 0.9 + drums + hats * 0.38 + vin;
  double R = (kr + wr) * 0.9 + bq(&lnBassLp[1], br) * 0.9 + drums + hats * 0.62 + vin;
  L = bq(&lnOut[0], L) * LN_LEVEL; R = bq(&lnOut[1], R) * LN_LEVEL;
  *l = tanh(L * 1.2) / 1.2; *r = tanh(R * 1.2) / 1.2;
}

// 7. Rainy café: a jazz piano trio (felt piano, walking upright bass,
// brushes) in a warm room, with rain on the window.
static const int cfProg[4][4] = {{58, 62, 65, 69}, {58, 62, 64, 69}, {57, 60, 64, 67}, {57, 60, 64, 65}};
static const int cfWalk[4][4] = {{43, 46, 50, 47}, {48, 52, 55, 46}, {41, 45, 48, 39}, {38, 41, 45, 42}};
static double cfT, cfNext; static int cfStep; static Kit cfKit; static Reverb cfRv;
static Biquad cfBassLp[2], cfRainHp[2], cfRainLp[2], cfOut[2];
static void cafe_init(void) {
  cfT = 0; cfNext = 0; cfStep = 0;
  piano_clear(); bass_clear(); kit_init(&cfKit); rv_init(&cfRv, 0.84, 0.5);
  for (int c = 0; c < 2; c++) {
    bq_lowpass(&cfBassLp[c], 900, 0.7); bq_highpass(&cfRainHp[c], 400, 0.7); bq_lowpass(&cfRainLp[c], 5000, 0.7);
    bq_lowpass(&cfOut[c], 8500, 0.7);
  }
}
static void cafe_step(int step) {
  int bar = step / 8, k = step % 8, c = bar % 4, b = k / 2;
  const double beat = 60.0 / 82.0;
  if (k == 0) for (int v = 0; v < 4; v++) piano_on(mtof(cfProg[c][v]), 0.42 * hum(), 1.4 * beat, 0.35 + 0.08 * v, 0.018 * v);
  if (k == 3) for (int v = 0; v < 4; v++) piano_on(mtof(cfProg[c][v]), 0.28 * hum(), 1.2 * beat, 0.35 + 0.08 * v, 0.014 * v);
  if (bar % 2 == 1 && k >= 4 && k <= 6) { // a short right-hand phrase every other bar
    int pick = (int)(rnd01() * 5); if (pick > 4) pick = 4;
    int note = pick < 4 ? cfProg[c][pick] + 12 : cfProg[c][1] + 24;
    piano_on(mtof(note), 0.3 * hum(), 0.5 * beat, 0.6, 0);
  }
  if (bar < 1) return; // the bass and brushes come in after a bar
  if (k % 2 == 0) {
    bass_on(1, mtof(cfWalk[c][b]), 0.6 * hum(), 0.9 * beat, 0.48);
    kit_brush(&cfKit, 0.18 * hum());
    if (b == 1 || b == 3) kit_brush(&cfKit, 0.30 * hum());
    if (k == 0) kit_kick(&cfKit, 0.35);
  } else {
    kit_hat(&cfKit, 0.06 * hum(), 0.05);
  }
}
static void cafe_tick(double *l, double *r) {
  const double beat = 60.0 / 82.0, swing = 0.62;
  cfT += 1.0 / FS;
  while (cfT >= cfNext) { cafe_step(cfStep); cfNext += beat * (cfStep % 2 == 0 ? swing : 1 - swing); cfStep++; }
  double pl = 0, pr = 0; piano_tick(&pl, &pr);
  double wl = rv_channel(&cfRv, 0, (pl + pr) * CF_SEND), wr = rv_channel(&cfRv, 1, (pl + pr) * CF_SEND);
  double bl = 0, br = 0; bass_tick(&bl, &br);
  double drums, hats; kit_tick(&cfKit, &drums, &hats);
  double rl = bq(&cfRainLp[0], bq(&cfRainHp[0], white() * 1.7)) * 0.035;
  double rr = bq(&cfRainLp[1], bq(&cfRainHp[1], white() * 1.7)) * 0.035;
  if (rnd01() < 30.0 / FS) { double amp = (0.02 + 0.06 * rnd01()) * 1.7, pan = rnd01() < 0.5 ? 0.0 : 1.0; voice_spawn(amp, 0.00136, 0, 1, pan, 1, 2000); }
  double dl = 0, dr = 0; voices_tick(&dl, &dr);
  double L = (pl + wl) * 0.85 + bq(&cfBassLp[0], bl) * 0.8 + drums * 0.55 + hats * 0.24 + rl + dl;
  double R = (pr + wr) * 0.85 + bq(&cfBassLp[1], br) * 0.8 + drums * 0.55 + hats * 0.56 + rr + dr;
  L = bq(&cfOut[0], L) * CF_LEVEL; R = bq(&cfOut[1], R) * CF_LEVEL;
  *l = tanh(L * 1.2) / 1.2; *r = tanh(R * 1.2) / 1.2;
}

// 8. Slow piano: unhurried arpeggios over a quiet pad, in a big soft room.
static const int spProg[4][6] = {{45, 52, 55, 59, 60, 64}, {41, 48, 52, 55, 57, 64}, {36, 43, 47, 50, 55, 59}, {43, 47, 50, 52, 55, 62}};
static const int spPat[8] = {0, 2, 3, 4, 5, 4, 3, 2};
static double spT, spNext; static int spStep; static ChordPad spPad; static Reverb spRv; static Biquad spAirLp, spAirHp, spOut[2];
static void slow_init(void) {
  spT = 0; spNext = 0; spStep = 0;
  piano_clear(); cp_init(&spPad, 1.5, 1400); rv_init(&spRv, 0.90, 0.45);
  bq_lowpass(&spAirLp, 5000, 0.7); bq_highpass(&spAirHp, 500, 0.7);
  bq_lowpass(&spOut[0], 7000, 0.7); bq_lowpass(&spOut[1], 7000, 0.7);
}
static void slow_step(int step) {
  int bar = step / 8, k = step % 8, c = bar % 4, idx = spPat[k];
  const double beat = 60.0 / 58.0;
  double vel = (k == 0 ? 0.38 : 0.22) * hum(), delay = 0.008 * rnd01();
  piano_on(mtof(spProg[c][idx]), vel, (k == 0 ? 3 : 1.2) * beat, 0.3 + 0.07 * idx, delay);
  if (k == 0) cp_set(&spPad, spProg[c]);
  if (bar % 4 == 3 && k == 6) piano_on(mtof(spProg[c][5] + 12), 0.2, 2 * beat, 0.7, 0); // one high note closes each turn
}
static void slow_tick(double *l, double *r) {
  const double eighth = 60.0 / 58.0 / 2.0;
  spT += 1.0 / FS;
  while (spT >= spNext) { slow_step(spStep); spNext += eighth; spStep++; }
  double pl = 0, pr = 0; piano_tick(&pl, &pr);
  double wl = rv_channel(&spRv, 0, (pl + pr) * SP_SEND), wr = rv_channel(&spRv, 1, (pl + pr) * SP_SEND);
  double pad = cp_tick(&spPad) * 0.0125 * 0.9;
  double air = bq(&spAirHp, bq(&spAirLp, white() * 1.7)) * 0.004;
  double L = pl + wl + pad + air, R = pr + wr + pad + air;
  L = bq(&spOut[0], L) * SP_LEVEL; R = bq(&spOut[1], R) * SP_LEVEL;
  *l = tanh(L * 1.2) / 1.2; *r = tanh(R * 1.2) / 1.2;
}

// 9. Sunday guitar: a soft, fingerpicked acoustic guitar in a small room.
// Strings low E to high e are 0 to 5; -1 is a string left out.
static const int gtChords[8][6] = {
  {-1, 48, 52, 55, 59, 64}, // Cmaj7
  {-1, 45, 52, 55, 60, 64}, // Am7
  {41, -1, 53, 57, 60, 64}, // Fmaj7
  {43, 47, 50, 55, 59, 64}, // G6
  {-1, 48, 52, 55, 59, 64}, // Cmaj7
  {40, 47, 52, 55, 62, 67}, // Em7
  {41, -1, 53, 57, 60, 64}, // Fmaj7
  {43, -1, 50, 55, 60, 67}, // Gsus4
};
// Which strings each eighth plucks: 1 bass, 2 second bass, 4 G, 8 B, 16 high e.
static const int gtPats[3][8] = {{1, 4, 8, 16, 2, 8, 4, 8}, {17, 4, 8, 4, 2, 4, 8, 4}, {1, 8, 4, 8, 18, 8, 4, 8}};
static const double gtPan[6] = {0.40, 0.44, 0.48, 0.52, 0.56, 0.60};
static double gtT, gtNext; static int gtStep, gtPat;
static Biquad gtBody[2][4], gtLp[2]; static Reverb gtRv;
static void guitar_init(void) {
  gtT = 0; gtNext = 0; gtStep = 0; gtPat = 0; ks_clear();
  for (int c = 0; c < 2; c++) {
    bq_bandpass(&gtBody[c][0], 100, 4); bq_bandpass(&gtBody[c][1], 204, 3.5);
    bq_bandpass(&gtBody[c][2], 410, 2.5); bq_bandpass(&gtBody[c][3], 2500, 0.9);
    bq_lowpass(&gtLp[c], 6500, 0.6);
  }
  rv_init(&gtRv, 0.82, 0.45);
}
static void gt_pluck(int str, int note, double vel, double bright, double t60, double delay) {
  double jitter = 0.006 * rnd01();
  ks_pluck(str, mtof(note), vel, bright, t60, gtPan[str], delay + jitter);
}
static void guitar_step(int step) {
  int bar = step / 8, k = step % 8, c = bar % 8;
  const int *ch = gtChords[c];
  if (k == 0) {
    // the left hand moves: strings whose note changes stop ringing
    for (int i = 0; i < NKS; i++) {
      if (ks[i].lvl * ks[i].rel < 1e-4 || ks[i].str < 0) continue;
      int want = ch[ks[i].str];
      if (want < 0 || fabs(mtof(want) - ks[i].f) > 0.5) ks[i].relDecay = decay_for(0.12);
    }
    gtPat = c == 0 ? 1 : (rnd01() < 0.7 ? 0 : 2);
  }
  int mask = gtPats[gtPat][k];
  int B = 0; while (ch[B] < 0) B++;
  int A = B + 1; while (ch[A] < 0) A++;
  double h = 0.88 + 0.24 * rnd01();
  if (mask & 1) gt_pluck(B, ch[B], 0.46 * h * (k == 0 ? 1.08 : 1.0), 0.25, 5.0, 0);
  if (mask & 2) gt_pluck(A, ch[A], 0.38 * h, 0.3, 4.2, 0);
  if (mask & 4) gt_pluck(3, ch[3], 0.33 * h, 0.5, 3.4, 0);
  if (mask & 8) gt_pluck(4, ch[4], 0.35 * h, 0.5, 3.2, 0);
  if (mask & 16) gt_pluck(5, ch[5], 0.40 * h, 0.55, 3.0, (mask & 1) ? 0.012 : 0);
  if (k == 7 && bar % 2 == 1 && rnd01() < 0.35) { // now and then a little lift on the top string
    int top = ch[5];
    gt_pluck(5, top + (top % 12 == 4 ? 3 : 2), 0.30 * h, 0.55, 2.6, 0);
  }
}
static void guitar_tick(double *l, double *r) {
  const double eighth = 60.0 / 66.0 / 2.0, swing = 0.54;
  gtT += 1.0 / FS;
  while (gtT >= gtNext) { guitar_step(gtStep); gtNext += eighth * 2 * (gtStep % 2 == 0 ? swing : 1 - swing); gtStep++; }
  double sl = 0, sr = 0; ks_tick(&sl, &sr);
  double in[2] = {sl, sr}, out[2];
  for (int c = 0; c < 2; c++) { // the guitar's body: its air and wood resonances
    double x = in[c];
    double y = x * 0.8 + bq(&gtBody[c][0], x) * 0.5 + bq(&gtBody[c][1], x) * 0.5 + bq(&gtBody[c][2], x) * 0.35 + bq(&gtBody[c][3], x) * 0.15;
    out[c] = bq(&gtLp[c], y);
  }
  double wl = rv_channel(&gtRv, 0, (out[0] + out[1]) * GT_SEND), wr = rv_channel(&gtRv, 1, (out[0] + out[1]) * GT_SEND);
  double L = (out[0] + wl) * GT_LEVEL, R = (out[1] + wr) * GT_LEVEL;
  *l = tanh(L * 1.2) / 1.2; *r = tanh(R * 1.2) / 1.2;
}

// 10-12. Binaural beats under warm chords: a tone in each ear a few hertz
// apart (the difference is the beat), a slow pad, and a soft bed. Needs
// headphones. Focus 14 Hz over brown noise, Calm 10 Hz over slow waves,
// Deep 6 Hz on its own.
static const double bbCarrier[3] = {196, 174, 136}, bbBeatHz[3] = {14, 10, 6}, bbLevel[3] = {BB_LEVEL_FOCUS, BB_LEVEL_CALM, BB_LEVEL_DEEP};
static const int bbChords[3][4][4] = {
  {{50, 57, 61, 64}, {47, 54, 57, 61}, {43, 50, 54, 57}, {45, 52, 54, 57}}, // Dmaj9, Bm9, Gmaj7, A6
  {{41, 48, 52, 57}, {38, 45, 48, 52}, {46, 53, 57, 60}, {48, 55, 60, 64}}, // Fmaj7, Dm9, Bbmaj7, C
  {{40, 47, 52, 55}, {36, 43, 48, 52}, {38, 45, 50, 53}, {35, 42, 47, 50}}, // Em, Cmaj7, Dm, Bm
};
static double bbT, bbNextChord, bbPh[2], bbSwell, bbWave; static int bbChord;
static ChordPad bbPad; static Reverb bbRv; static Brown bbB[2]; static Biquad bbBedHp[2], bbBedLp[2], bbWaveLp[2], bbOut[2];
static void binaural_init(void) {
  bbT = 0; bbNextChord = 0; bbPh[0] = bbPh[1] = 0; bbSwell = 0; bbWave = 0; bbChord = 0;
  cp_init(&bbPad, 3.0, 1400); rv_init(&bbRv, 0.90, 0.5);
  for (int c = 0; c < 2; c++) {
    bbB[c].y = 0; bq_highpass(&bbBedHp[c], 25, 0.7); bq_lowpass(&bbBedLp[c], 600, 0.7);
    bq_lowpass(&bbWaveLp[c], 900, 0.7); bq_lowpass(&bbOut[c], 5000, 0.7);
  }
}
static void binaural_tick(int kind, double *l, double *r) {
  bbT += 1.0 / FS;
  if (bbT >= bbNextChord) { cp_set(&bbPad, bbChords[kind][bbChord % 4]); bbChord++; bbNextChord += 12; }
  bbSwell += TAU * 0.05 / FS; if (bbSwell > TAU) bbSwell -= TAU;
  double swell = 0.85 + 0.15 * sin(bbSwell);
  bbPh[0] += TAU * bbCarrier[kind] / FS; bbPh[1] += TAU * (bbCarrier[kind] + bbBeatHz[kind]) / FS;
  if (bbPh[0] > TAU) bbPh[0] -= TAU;
  if (bbPh[1] > TAU) bbPh[1] -= TAU;
  double pad = cp_tick(&bbPad) * 0.03;
  double wl = rv_channel(&bbRv, 0, pad * BB_SEND), wr = rv_channel(&bbRv, 1, pad * BB_SEND);
  double bedL = 0, bedR = 0;
  if (kind == 0) {
    bedL = bq(&bbBedLp[0], bq(&bbBedHp[0], brown(&bbB[0]))) * BB_BROWN;
    bedR = bq(&bbBedLp[1], bq(&bbBedHp[1], brown(&bbB[1]))) * BB_BROWN;
  } else if (kind == 1) {
    bbWave += TAU / (9.5 * FS); if (bbWave > TAU) bbWave -= TAU;
    double e = (0.35 + 0.65 * (0.5 + 0.5 * sin(bbWave))) * 0.12;
    bedL = bq(&bbWaveLp[0], white() * 1.7) * e;
    bedR = bq(&bbWaveLp[1], white() * 1.7) * e;
  }
  double L = sin(bbPh[0]) * 0.11 * swell + pad + wl + bedL;
  double R = sin(bbPh[1]) * 0.11 * swell + pad + wr + bedR;
  L = bq(&bbOut[0], L) * bbLevel[kind]; R = bq(&bbOut[1], R) * bbLevel[kind];
  *l = tanh(L * 1.2) / 1.2; *r = tanh(R * 1.2) / 1.2;
}
static void bfocus_tick(double *l, double *r) { binaural_tick(0, l, r); }
static void bcalm_tick(double *l, double *r) { binaural_tick(1, l, r); }
static void bdeep_tick(double *l, double *r) { binaural_tick(2, l, r); }

// ---------- render ----------
static void write_wav(const char *path, const float *data, int frames) {
  FILE *f = fopen(path, "wb");
  int bytes = frames * 4;
  int32_t i32; int16_t i16;
  fwrite("RIFF", 1, 4, f); i32 = 36 + bytes; fwrite(&i32, 4, 1, f); fwrite("WAVEfmt ", 1, 8, f);
  i32 = 16; fwrite(&i32, 4, 1, f); i16 = 1; fwrite(&i16, 2, 1, f); i16 = 2; fwrite(&i16, 2, 1, f);
  i32 = 44100; fwrite(&i32, 4, 1, f); i32 = 44100 * 4; fwrite(&i32, 4, 1, f); i16 = 4; fwrite(&i16, 2, 1, f); i16 = 16; fwrite(&i16, 2, 1, f);
  fwrite("data", 1, 4, f); i32 = bytes; fwrite(&i32, 4, 1, f);
  for (int i = 0; i < frames * 2; i++) { double x = data[i]; if (x > 1) x = 1; if (x < -1) x = -1; i16 = (int16_t)(x * 32767); fwrite(&i16, 2, 1, f); }
  fclose(f);
}

int main(int argc, char **argv) {
  double seconds = argc > 1 ? atof(argv[1]) : 20;
  const char *names[] = {"brown", "rain", "ocean", "fire", "lofi", "late", "cafe", "piano", "guitar", "bfocus", "bcalm", "bdeep"};
  void (*inits[])(void) = {brown_init, rain_init, ocean_init, fire_init, lofi_init, late_init, cafe_init, slow_init, guitar_init, binaural_init, binaural_init, binaural_init};
  Scape ticks[] = {brown_tick, rain_tick, ocean_tick, fire_tick, lofi_tick, late_tick, cafe_tick, slow_tick, guitar_tick, bfocus_tick, bcalm_tick, bdeep_tick};
#define NSCAPE 12
  int frames = (int)(seconds * FS);
  float *buf = malloc(sizeof(float) * frames * 2);
  double gains[NSCAPE] = {1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1};
  for (int i = 0; i < NSCAPE && 2 + i < argc; i++) gains[i] = atof(argv[2 + i]);
  const char *only = getenv("ONLY");
  for (int s = 0; s < NSCAPE; s++) {
    if (only && !strstr(only, names[s])) continue;
    if (getenv("RESEED")) rng = 0x9E3779B97F4A7C15ULL; // start each like a fresh app generator (parity.sh)
    memset(voices, 0, sizeof voices);
    inits[s]();
    Biquad dcL, dcR; memset(&dcL, 0, sizeof dcL); memset(&dcR, 0, sizeof dcR);
    bq_highpass(&dcL, 35, 0.707); bq_highpass(&dcR, 35, 0.707);
    double sum = 0, peak = 0;
    for (int i = 0; i < frames; i++) {
      double l, r; ticks[s](&l, &r);
      l = softclip(bq(&dcL, l) * gains[s]); r = softclip(bq(&dcR, r) * gains[s]);
      // Master: fade in over 1.5s like the app does.
      double g = i < 1.5 * FS ? i / (1.5 * FS) : 1;
      if (i > frames - FS) g *= (frames - i) / FS;
      l *= g; r *= g;
      buf[2 * i] = (float)l; buf[2 * i + 1] = (float)r;
      sum += l * l + r * r; if (fabs(l) > peak) peak = fabs(l); if (fabs(r) > peak) peak = fabs(r);
    }
    double rms = sqrt(sum / (2.0 * frames));
    printf("%-6s rms %.3f (%.1f dBFS) peak %.3f\n", names[s], rms, 20 * log10(rms), peak);
    char path[256]; snprintf(path, sizeof path, "%s.wav", names[s]);
    write_wav(path, buf, frames);
  }
  return 0;
}
