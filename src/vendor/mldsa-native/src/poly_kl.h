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
 */

#ifndef MLD_POLY_KL_H
#define MLD_POLY_KL_H

#include "cbmc.h"
#include "common.h"
#include "poly.h"


#define mld_poly_use_hint MLD_NAMESPACE_KL(poly_use_hint)
/**
 * Use hint polynomial h to correct the high bits of a in-place.
 *
 * @param[in,out] a Input/output polynomial.
 * @param[in]     h Hint polynomial.
 */
MLD_INTERNAL_API
void mld_poly_use_hint(mld_poly *a, const mld_poly *h)
;



#define mld_poly_challenge MLD_NAMESPACE_KL(poly_challenge)
/**
 * Samples polynomial with MLDSA_TAU nonzero coefficients in {-1, 1} using the
 * output stream of SHAKE256(seed).
 *
 * @spec{Implements @[FIPS204, Algorithm 29, SampleInBall].}
 *
 * @param[out] c    Pointer to output polynomial.
 * @param[in]  seed Byte array containing seed of length MLDSA_CTILDEBYTES.
 */
MLD_INTERNAL_API
void mld_poly_challenge(mld_poly *c, const uint8_t seed[MLDSA_CTILDEBYTES])
;




#define mld_polyz_unpack MLD_NAMESPACE_KL(polyz_unpack)
/**
 * Unpack polynomial z with coefficients in
 * [-(MLDSA_GAMMA1 - 1), MLDSA_GAMMA1].
 *
 * @spec{Implements @[FIPS204, Algorithm 19, BitUnpack].}
 *
 * @param[out] r Pointer to output polynomial.
 * @param[in]  a Byte array with bit-packed polynomial.
 */
MLD_INTERNAL_API
void mld_polyz_unpack(mld_poly *r, const uint8_t a[MLDSA_POLYZ_PACKEDBYTES])
;

#define mld_polyw1_pack MLD_NAMESPACE_KL(polyw1_pack)
/**
 * Bit-pack polynomial w1. Input coefficients must be in
 * [0, (MLDSA_Q-1)/(2*MLDSA_GAMMA2)), i.e. [0, 43] for ML-DSA-44 and [0, 15]
 * for ML-DSA-65/87. Dispatches to the value-specialized variant for the
 * selected parameter set.
 *
 * @spec{Implements @[FIPS204, Algorithm 16, SimpleBitPack].}
 *
 * @param[out] r Pointer to output byte array with at least
 *               MLDSA_POLYW1_PACKEDBYTES bytes.
 * @param[in]  a Pointer to input polynomial.
 */
static MLD_INLINE void mld_polyw1_pack(uint8_t r[MLDSA_POLYW1_PACKEDBYTES],
                                       const mld_poly *a)
{
  mld_polyw1_pack_32(r, a);
}


#endif /* !MLD_POLY_KL_H */
