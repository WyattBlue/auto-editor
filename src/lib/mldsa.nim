## ML-DSA-65 (FIPS 204) signature verification
##
## The C is mldsa-native v2.1.0 (github.com/pq-code-package/mldsa-native,
## commit c9999d77), in src/vendor/mldsa-native: its portable C alone, without
## the assembly backends, so it builds for wasm as it does anywhere else.
## Only ML-DSA-65 verifying in portable C is kept; making keys and signatures
## is left to whatever holds the private key. The rest, and upstream's debug
## and CBMC proof scaffolding, were cut mechanically, and what's left compiles
## to the same code as before. To redo it on a new version, join each `#if`
## line's backslash continuations, then on every .c and .h run
##   unifdef -m -DMLD_CONFIG_NO_KEYPAIR_API -DMLD_CONFIG_NO_SIGN_API
##     -DMLD_CONFIG_NO_RANDOMIZED_API -UMLD_CONFIG_NO_VERIFY_API -UMLD_UNIT_TEST
##     -UMLD_CONFIG_CORE_API_ONLY -UMLD_CONFIG_REDUCE_RAM
##     -UMLD_CONFIG_SERIAL_FIPS202_ONLY -UMLDSA_DEBUG -UCBMC
##     -UMLD_CONFIG_MULTILEVEL_BUILD -UMLD_CONFIG_MULTILEVEL_WITH_SHARED
##     -UMLD_CONFIG_MULTILEVEL_NO_SHARED -DMLD_CONFIG_PARAMETER_SET=65
## plus -U for every MLD_USE_NATIVE_* and MLD_CONFIG_USE_NATIVE_* name in the
## source. Outside src/cbmc.h delete every `__contract__(...)`, `__loop__(...)`,
## `cassert(...);` and `mld_assert*(...);`. Delete src/debug.[ch] and their
## includes, mldsa_native.h, and mldsa_native.c's `#undef` block, which is for
## building several parameter sets into one file.

{.push raises: [].}

from std/strutils import replace, rsplit

const
  Mldsa65PublicKeySize* = 1952
  Mldsa65SignatureSize* = 3309
  Mldsa65MaxContext* = 255

  # src/lib/mldsa.nim -> src. Not std/os's `/`, which joins with the
  # target's separator, and a Windows build is compiled on a Mac.
  vendorDir = currentSourcePath().replace('\\', '/').rsplit('/', maxsplit = 2)[0] &
    "/vendor/mldsa-native"

# The one file that includes all the others; its own prefix, so a program
# that also links another ML-DSA doesn't collide with this one.
{.compile(vendorDir & "/mldsa_native.c",
  "-I\"" & vendorDir & "\" -DMLD_CONFIG_PARAMETER_SET=65 " &
  "-DMLD_CONFIG_NAMESPACE_PREFIX=ae_mldsa65 -DMLD_CONFIG_NO_KEYPAIR_API " &
  "-DMLD_CONFIG_NO_SIGN_API -DMLD_CONFIG_INTERNAL_API_QUALIFIER=static").}

proc ae_mldsa65_verify(sig, m: ptr byte, mlen: csize_t, ctx: ptr byte,
  ctxlen: csize_t, pk: ptr byte): cint {.importc, cdecl.}

proc mldsa65Verify*(pk, msg, sig: openArray[byte], ctx = ""): bool =
  ## Whether `sig` is `pk`'s signature of `msg`: FIPS 204's ML-DSA.Verify
  ## (the "pure" one, of the message itself, not of a hash of it). `ctx` is
  ## its context string, which the signer has to have given too: a
  ## different one per use keeps a signature made for one from passing as
  ## another's.
  if pk.len != Mldsa65PublicKeySize or sig.len != Mldsa65SignatureSize or
      ctx.len > Mldsa65MaxContext:
    return false
  let m = if msg.len > 0: cast[ptr byte](unsafeAddr msg[0]) else: nil
  let c = if ctx.len > 0: cast[ptr byte](unsafeAddr ctx[0]) else: nil
  ae_mldsa65_verify(cast[ptr byte](unsafeAddr sig[0]), m, msg.len.csize_t, c,
    ctx.len.csize_t, cast[ptr byte](unsafeAddr pk[0])) == 0
