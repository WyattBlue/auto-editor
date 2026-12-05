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

#ifndef MLD_PACKING_H
#define MLD_PACKING_H

#include "polyvec.h"
#include "polyvec_lazy.h"




#define mld_unpack_pk_t1 MLD_NAMESPACE_KL(unpack_pk_t1)
/**
 * Unpack a single polynomial of the t1 component of a public key
 * pk = (rho, t1).
 *
 * @spec{Partially implements @[FIPS204, Algorithm 23, pkDecode] (one polynomial
 * of t1).}
 *
 * @param[out] t1 Pointer to output polynomial t1[i].
 * @param[in]  pk Byte array containing bit-packed pk.
 * @param      i  Row index, must be < MLDSA_K.
 */
MLD_INTERNAL_API
void mld_unpack_pk_t1(mld_poly *t1,
                      const uint8_t pk[MLDSA_CRYPTO_PUBLICKEYBYTES],
                      unsigned int i)
;


#define mld_sig_unpack_hints MLD_NAMESPACE_KL(sig_unpack_hints)
/**
 * Decode and validate a single row of the hint vector h from a signature
 * buffer.
 *
 * The hint encoding is shared across all rows (a count array followed by a
 * single index list), so this function performs the validation relevant to
 * row i:
 *   - the i'th hint count is non-decreasing and bounded by MLDSA_OMEGA;
 *   - the indices for row i are strictly ascending;
 *   - on i == MLDSA_K - 1, the trailing index slots are zero.
 *
 * Callers must invoke this for every i in [0, 1, .., MLDSA_K - 1]; if any
 * call returns MLD_ERR_FAIL the encoding is malformed and the signature must
 * be rejected.
 *
 * @spec{Implements @[FIPS204, Algorithm 21, HintBitUnpack] (one row; part of
 * @[FIPS204, Algorithm 27, sigDecode]).}
 *
 * @param[out] h   Pointer to output polynomial h[i].
 * @param[in]  sig Signature buffer.
 * @param      i   Row index, must be < MLDSA_K.
 *
 * @retval 0            Hints were decoded successfully.
 * @retval MLD_ERR_FAIL Hints are malformed.
 */
MLD_INTERNAL_API
MLD_MUST_CHECK_RETURN_VALUE
int mld_sig_unpack_hints(mld_poly *h, const uint8_t sig[MLDSA_CRYPTO_BYTES],
                         unsigned int i)
;

#endif /* !MLD_PACKING_H */
