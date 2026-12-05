/*
 * Copyright (c) The mldsa-native project authors
 * SPDX-License-Identifier: Apache-2.0 OR ISC OR MIT
 */

/* References
 * ==========
 *
 * - [FIPS204]
 *   FIPS 204 Module-Lattice-Based Digital Signature Standard
 *   National Institute of Standards and Technology
 *   https://csrc.nist.gov/pubs/fips/204/final
 *
 * - [mupq]
 *   Common files for pqm4, pqm3, pqriscv
 *   Kannwischer, Petri, Rijneveld, Schwabe, Stoffelen
 *   https://github.com/mupq/mupq
 *
 * - [supercop]
 *   SUPERCOP benchmarking framework
 *   Daniel J. Bernstein
 *   http://bench.cr.yp.to/supercop.html
 *
 * - [tweetfips]
 *   'tweetfips202' FIPS202 implementation
 *   Van Assche, Bernstein, Schwabe
 *   https://keccak.team/2015/tweetfips202.html
 */

/* Based on the CC0 implementation from @[mupq] and the public domain
 * implementation @[supercop, crypto_hash/keccakc512/simple/]
 * by Ronny Van Keer, and the public domain @[tweetfips] implementation. */

#include <stddef.h>

#include "../common.h"
#include "../ct.h"
#include "fips202.h"
#include "keccakf1600.h"

/**
 * Initializes the Keccak state.
 *
 * @param[out] s Pointer to Keccak state.
 */
static void keccak_init(uint64_t s[MLD_KECCAK_LANES])
{
  mld_memset(s, 0, sizeof(uint64_t) * MLD_KECCAK_LANES);
}

/**
 * Absorb step of Keccak; incremental.
 *
 * @param[in,out] s     Pointer to Keccak state.
 * @param         pos   Position in current block to be absorbed.
 * @param         r     Rate in bytes (e.g., 168 for SHAKE128).
 * @param[in]     in    Pointer to input to be absorbed into s.
 * @param         inlen Length of input in bytes.
 *
 * @return New position pos in current block.
 */
static unsigned int keccak_absorb(uint64_t s[MLD_KECCAK_LANES],
                                  unsigned int pos, unsigned int r,
                                  const uint8_t *in, size_t inlen)
{
  while (inlen >= r - pos)
  {
    mld_keccakf1600_xor_bytes(s, in, pos, r - pos);
    inlen -= r - pos;
    in += r - pos;
    mld_keccakf1600_permute(s);
    pos = 0;
  }
  /* Safety: At this point, inlen < r, so the truncation to unsigned is safe. */
  mld_keccakf1600_xor_bytes(s, in, pos, (unsigned)inlen);

  /* Safety: At this point, inlen < r and pos <= r so the truncation to unsigned
   * is safe. */
  return (unsigned)(pos + inlen);
}

/**
 * Finalize absorb step.
 *
 * @param[in,out] s   Pointer to Keccak state.
 * @param         pos Position in current block to be absorbed.
 * @param         r   Rate in bytes (e.g., 168 for SHAKE128).
 * @param         p   Domain separation byte.
 */
static void keccak_finalize(uint64_t s[MLD_KECCAK_LANES], unsigned int pos,
                            unsigned int r, uint8_t p)
{
  uint8_t b = 0x80;
  mld_keccakf1600_xor_bytes(s, &p, pos, 1);
  mld_keccakf1600_xor_bytes(s, &b, r - 1, 1);
}

/**
 * Squeeze step of Keccak. Squeezes arbitrarily many bytes. Modifies the
 * state. Can be called multiple times to keep squeezing, i.e., is
 * incremental.
 *
 * @param[out]    out    Pointer to output data.
 * @param         outlen Number of bytes to be squeezed (written to out).
 * @param[in,out] s      Pointer to input/output Keccak state.
 * @param         pos    Number of bytes in current block already squeezed.
 * @param         r      Rate in bytes (e.g., 168 for SHAKE128).
 *
 * @return New position pos in current block.
 */
static unsigned int keccak_squeeze(uint8_t *out, size_t outlen,
                                   uint64_t s[MLD_KECCAK_LANES],
                                   unsigned int pos, unsigned int r)
{
  unsigned int i;
  size_t out_offset = 0;

  /* Reference: This code is re-factored from the reference implementation
   * to facilitate proof with CBMC and to improve readability.
   *
   * Take a mutable copy of outlen to count down the number of bytes
   * still to squeeze. The initial value of outlen is needed for the CBMC
   * assigns() clauses. */
  size_t bytes_to_go = outlen;

  while (bytes_to_go > 0)
  {
    if (pos == r)
    {
      mld_keccakf1600_permute(s);
      pos = 0;
    }
    /* Safety: If bytes_to_go < r - pos, truncation to unsigned is safe. */
    i = bytes_to_go < r - pos ? (unsigned)bytes_to_go : r - pos;
    mld_keccakf1600_extract_bytes(s, out + out_offset, pos, i);
    bytes_to_go -= i;
    pos += i;
    out_offset += i;
  }

  return pos;
}

MLD_INTERNAL_API
void mld_shake128_init(mld_shake128ctx *state)
{
  keccak_init(state->s);
  state->pos = 0;
}

MLD_INTERNAL_API
void mld_shake128_absorb(mld_shake128ctx *state, const uint8_t *in,
                         size_t inlen)
{
  state->pos = keccak_absorb(state->s, state->pos, SHAKE128_RATE, in, inlen);
}

MLD_INTERNAL_API
void mld_shake128_finalize(mld_shake128ctx *state)
{
  keccak_finalize(state->s, state->pos, SHAKE128_RATE, 0x1F);
  state->pos = SHAKE128_RATE;
}

MLD_INTERNAL_API
void mld_shake128_squeeze(uint8_t *out, size_t outlen, mld_shake128ctx *state)
{
  state->pos = keccak_squeeze(out, outlen, state->s, state->pos, SHAKE128_RATE);
}

MLD_INTERNAL_API
void mld_shake128_release(mld_shake128ctx *state)
{
  /* @[FIPS204, Section 3.6.3] Destruction of intermediate values. */
  mld_zeroize(state, sizeof(mld_shake128ctx));
}

MLD_INTERNAL_API
void mld_shake256_init(mld_shake256ctx *state)
{
  keccak_init(state->s);
  state->pos = 0;
}

MLD_INTERNAL_API
void mld_shake256_absorb(mld_shake256ctx *state, const uint8_t *in,
                         size_t inlen)
{
  state->pos = keccak_absorb(state->s, state->pos, SHAKE256_RATE, in, inlen);
}

MLD_INTERNAL_API
void mld_shake256_finalize(mld_shake256ctx *state)
{
  keccak_finalize(state->s, state->pos, SHAKE256_RATE, 0x1F);
  state->pos = SHAKE256_RATE;
}

MLD_INTERNAL_API
void mld_shake256_squeeze(uint8_t *out, size_t outlen, mld_shake256ctx *state)
{
  state->pos = keccak_squeeze(out, outlen, state->s, state->pos, SHAKE256_RATE);
}

MLD_INTERNAL_API
void mld_shake256_release(mld_shake256ctx *state)
{
  /* @[FIPS204, Section 3.6.3] Destruction of intermediate values. */
  mld_zeroize(state, sizeof(mld_shake256ctx));
}

MLD_INTERNAL_API
void mld_shake256(uint8_t *out, size_t outlen, const uint8_t *in, size_t inlen)
{
  mld_shake256ctx state;

  mld_shake256_init(&state);
  mld_shake256_absorb(&state, in, inlen);
  mld_shake256_finalize(&state);
  mld_shake256_squeeze(out, outlen, &state);
  mld_shake256_release(&state);
}

