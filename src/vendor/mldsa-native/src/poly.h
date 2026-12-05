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

#ifndef MLD_POLY_H
#define MLD_POLY_H

#include "cbmc.h"
#include "common.h"
#include "reduce.h"
#include "rounding.h"

/* Absolute exclusive upper bound for the output of fqmul */
#define MLD_FQMUL_BOUND ((5 * MLDSA_Q + 3) / 4)
/* Absolute exclusive upper bound for the output of the forward NTT */
#define MLD_NTT_BOUND (9 * MLD_FQMUL_BOUND)
/* Absolute exclusive upper bound for the output of the inverse NTT*/
#define MLD_INTT_BOUND MLDSA_Q

/**
 * Element of R_q = Z_q[X]/(X^n + 1). Represents polynomial
 * coeffs[0] + X*coeffs[1] + X^2*coeffs[2] + ... + X^{n-1}*coeffs[n-1].
 */
typedef struct
{
  int32_t coeffs[MLDSA_N]; /**< Polynomial coefficients. */
} MLD_ALIGN mld_poly;

#define mld_poly_reduce MLD_NAMESPACE(poly_reduce)
/**
 * In-place reduction of all coefficients of polynomial to representative in
 * [-MLD_REDUCE32_RANGE_MAX, MLD_REDUCE32_RANGE_MAX].
 *
 * @param[in,out] a Pointer to input/output polynomial.
 */
MLD_INTERNAL_API
void mld_poly_reduce(mld_poly *a)
;

#define mld_poly_caddq MLD_NAMESPACE(poly_caddq)
/**
 * For all coefficients of in/out polynomial add MLDSA_Q if coefficient is
 * negative.
 *
 * @param[in,out] a Pointer to input/output polynomial.
 */
MLD_INTERNAL_API
void mld_poly_caddq(mld_poly *a)
;


#define mld_poly_sub MLD_NAMESPACE(poly_sub)
/**
 * Subtract polynomials. No modular reduction is performed.
 *
 * @param[in,out] r Pointer to input-output polynomial.
 * @param[in]     b Pointer to input polynomial that should be subtracted from
 *                  r. Must be disjoint from r.
 */
/*
 * NOTE: The reference implementation uses a 3-argument poly_sub.
 * We specialize to the accumulator form to avoid reasoning about aliasing.
 */
MLD_INTERNAL_API
void mld_poly_sub(mld_poly *r, const mld_poly *b)
;

#define mld_poly_shiftl MLD_NAMESPACE(poly_shiftl)
/**
 * Multiply polynomial by 2^MLDSA_D without modular reduction. Assumes input
 * coefficients to be less than 2^{31-MLDSA_D} in absolute value.
 *
 * @param[in,out] a Pointer to input/output polynomial.
 */
MLD_INTERNAL_API
void mld_poly_shiftl(mld_poly *a)
;

#define mld_poly_ntt MLD_NAMESPACE(poly_ntt)
/**
 * In-place forward NTT. Output coefficients are bounded by MLD_NTT_BOUND in
 * absolute value.
 *
 * @spec{Implements @[FIPS204, Algorithm 41, NTT].}
 *
 * @param[in,out] a Pointer to input/output polynomial.
 */
MLD_INTERNAL_API
void mld_poly_ntt(mld_poly *a)
;


#define mld_poly_invntt_tomont MLD_NAMESPACE(poly_invntt_tomont)
/**
 * In-place inverse NTT.
 *
 * Input coefficients need to be less than MLDSA_Q in absolute value and
 * output coefficients are bounded by MLD_INTT_BOUND.
 *
 * @spec{Implements @[FIPS204, Algorithm 42, NTT^{-1}] up to scaling:
 * The input is scaled by 2^{-32} as a result of the Montgomery base
 * multiplication. The output is in normal domain. In other words, this
 * function implements `NTT^{-1} o mult(2^32)`.}
 *
 * @param[in,out] a Pointer to input/output polynomial.
 */
MLD_INTERNAL_API
void mld_poly_invntt_tomont(mld_poly *a)
;

#define mld_poly_pointwise_montgomery MLD_NAMESPACE(poly_pointwise_montgomery)
/**
 * Pointwise multiplication of polynomials. Destructive in the first argument.
 *
 * @spec{Implements @[FIPS204, Algorithm 45, MultiplyNTT], up to scaling: The
 * input is in normal domain, the output is scaled by 2^{-32} as a result of
 * the use of Montgomery multiplication. In other words, this function
 * implements `mult(2^{-32}) o MultiplyNTT`.}
 *
 * @param[in,out] a Pointer to first input/output polynomial. On entry, holds
 *                  the first multiplicand; on exit, holds the product
 *                  a * b * 2^{-32}.
 * @param[in]     b Pointer to second input polynomial.
 */
MLD_INTERNAL_API
void mld_poly_pointwise_montgomery(mld_poly *a, const mld_poly *b)
;


#define mld_poly_uniform MLD_NAMESPACE(poly_uniform)
/**
 * Sample polynomial with uniformly random coefficients in [0, MLDSA_Q-1] by
 * performing rejection sampling on the output stream of SHAKE128(seed|nonce).
 *
 * @spec{Implements @[FIPS204, Algorithm 30, RejNTTPoly].}
 *
 * @param[out] a    Pointer to output polynomial.
 * @param[in]  seed Byte array with seed of length MLDSA_SEEDBYTES and the
 *                  packed 2-byte nonce.
 */
MLD_INTERNAL_API
void mld_poly_uniform(mld_poly *a, const uint8_t seed[MLDSA_SEEDBYTES + 2])
;

#define mld_poly_uniform_4x MLD_NAMESPACE(poly_uniform_4x)
/**
 * Generate four polynomials using rejection sampling on (pseudo-)uniformly
 * random bytes sampled from a seed.
 *
 * @spec{Implements @[FIPS204, Algorithm 30, RejNTTPoly] (four-way batched).}
 *
 * @param[out] vec0 Pointer to first polynomial to be sampled.
 * @param[out] vec1 Pointer to second polynomial to be sampled.
 * @param[out] vec2 Pointer to third polynomial to be sampled.
 * @param[out] vec3 Pointer to fourth polynomial to be sampled.
 * @param[in]  seed Pointer to consecutive array of seed buffers of size
 *                  MLDSA_SEEDBYTES + 2 each, plus padding for alignment.
 */
MLD_INTERNAL_API
void mld_poly_uniform_4x(mld_poly *vec0, mld_poly *vec1, mld_poly *vec2,
                         mld_poly *vec3,
                         uint8_t seed[4][MLD_ALIGN_UP(MLDSA_SEEDBYTES + 2)])
;


#define mld_polyt1_unpack MLD_NAMESPACE(polyt1_unpack)
/**
 * Unpack polynomial t1 with 10-bit coefficients. Output coefficients are
 * standard representatives.
 *
 * @spec{Implements @[FIPS204, Algorithm 18, SimpleBitUnpack].}
 *
 * @param[out] r Pointer to output polynomial.
 * @param[in]  a Byte array with bit-packed polynomial.
 */
MLD_INTERNAL_API
void mld_polyt1_unpack(mld_poly *r, const uint8_t a[MLDSA_POLYT1_PACKEDBYTES])
;



#define mld_poly_chknorm MLD_NAMESPACE(poly_chknorm)
/**
 * Check infinity norm of polynomial against given bound. Assumes input
 * coefficients were reduced by mld_reduce32().
 *
 * @spec{@[FIPS204] defines the infinity norm via signed canonical reduction
 * (mod± MLDSA_Q) prior to applying the bounds check. However,
 * `-B < (a mod± MLDSA_Q) < B` is equivalent to `-B < a < B` under the
 * assumption that `B <= MLDSA_Q - MLD_REDUCE32_RANGE_MAX` (cf. the assertion in
 * the code). Hence, this contract and implementation are correct without
 * reduction.}
 *
 * @param[in] a Pointer to polynomial.
 * @param     B Norm bound.
 *
 * @return 0 if norm is strictly smaller than
 *         B <= (MLDSA_Q - MLD_REDUCE32_RANGE_MAX) and 0xFFFFFFFF otherwise.
 */
MLD_INTERNAL_API
MLD_MUST_CHECK_RETURN_VALUE
uint32_t mld_poly_chknorm(const mld_poly *a, int32_t B)
;

#if defined(MLD_CONFIG_MULTILEVEL_WITH_SHARED) || MLD_CONFIG_PARAMETER_SET == 44
#define mld_polyw1_pack_88 MLD_NAMESPACE(polyw1_pack_88)
/**
 * Bit-pack polynomial w1, using 6 bits per coefficient.
 * This is the variant for parameter sets with MLDSA_GAMMA2 = (MLDSA_Q-1)/88
 * (ML-DSA-44), for which w1 coefficients lie in [0, 43].
 *
 * @param[out] r Pointer to output byte array (MLDSA_POLYW1_PACKEDBYTES_88).
 * @param[in]  a Pointer to input polynomial.
 */
MLD_INTERNAL_API
void mld_polyw1_pack_88(uint8_t r[MLDSA_POLYW1_PACKEDBYTES_88],
                        const mld_poly *a)
;
#endif /* MLD_CONFIG_MULTILEVEL_WITH_SHARED || MLD_CONFIG_PARAMETER_SET == 44  */

#define mld_polyw1_pack_32 MLD_NAMESPACE(polyw1_pack_32)
/**
 * Bit-pack polynomial w1, using 4 bits per coefficient.
 * This is the variant for parameter sets with MLDSA_GAMMA2 = (MLDSA_Q-1)/32
 * (ML-DSA-65 and ML-DSA-87), for which w1 coefficients lie in [0, 15].
 *
 * @param[out] r Pointer to output byte array (MLDSA_POLYW1_PACKEDBYTES_32).
 * @param[in]  a Pointer to input polynomial.
 */
MLD_INTERNAL_API
void mld_polyw1_pack_32(uint8_t r[MLDSA_POLYW1_PACKEDBYTES_32],
                        const mld_poly *a)
;


#endif /* !MLD_POLY_H */
