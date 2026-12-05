/*
 * Copyright (c) The mlkem-native project authors
 * Copyright (c) The mldsa-native project authors
 * SPDX-License-Identifier: Apache-2.0 OR ISC OR MIT
 */
#ifndef MLD_FIPS202_FIPS202X4_H
#define MLD_FIPS202_FIPS202X4_H

#include "../common.h"


#include <stddef.h>

#include "../cbmc.h"
#include "fips202.h"
#include "keccakf1600.h"

/** Context for the non-incremental 4-way SHAKE128 API. */
typedef struct
{
  uint64_t ctx[MLD_KECCAK_LANES *
               MLD_KECCAK_WAY]; /**< 4-way Keccak state, stored sequentially. */
} mld_shake128x4ctx;

/** Context for the 4-way batched SHAKE256 XOF. */
typedef struct
{
  uint64_t ctx[MLD_KECCAK_LANES *
               MLD_KECCAK_WAY]; /**< Interleaved 4-way Keccak state. */
} mld_shake256x4ctx;

#define mld_shake128x4_absorb_once MLD_NAMESPACE(shake128x4_absorb_once)
MLD_INTERNAL_API
void mld_shake128x4_absorb_once(mld_shake128x4ctx *state, const uint8_t *in0,
                                const uint8_t *in1, const uint8_t *in2,
                                const uint8_t *in3, size_t inlen)
;

#define mld_shake128x4_squeezeblocks MLD_NAMESPACE(shake128x4_squeezeblocks)
MLD_INTERNAL_API
void mld_shake128x4_squeezeblocks(uint8_t *out0, uint8_t *out1, uint8_t *out2,
                                  uint8_t *out3, size_t nblocks,
                                  mld_shake128x4ctx *state)
;

#define mld_shake128x4_init MLD_NAMESPACE(shake128x4_init)
MLD_INTERNAL_API
void mld_shake128x4_init(mld_shake128x4ctx *state);

#define mld_shake128x4_release MLD_NAMESPACE(shake128x4_release)
MLD_INTERNAL_API
void mld_shake128x4_release(mld_shake128x4ctx *state);


#endif /* !MLD_FIPS202_FIPS202X4_H */
