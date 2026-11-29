-- | Limits, tolerances and return codes, mirroring the C reference.
--
-- All values are those of the default (non-BIGFOOT) build.
module Uneda.Types
  ( -- * Limits (C: TCL_source/DTLparameters.h, TCL_source/TCL.h)
    maxAlts
  , maxCons
  , maxCopa
  , maxNopa
  , maxStmts
  , maxTerms
    -- * Tolerances (C: TCL_source/TCLinternal.h)
  , eps
  , eps100
    -- * Return codes
  , TclCode (..)
  , tclCodeValue
  , DtlCode (..)
  , dtlCodeValue
  , Rc (..)
  , toRcode
    -- * C-compatible min/max
  , cmax
  , cmin
  ) where

-- | Max number of alternatives (@MAX_ALTS@).
maxAlts :: Int
maxAlts = 100

-- | Max number of real consequences over all alternatives (@MAX_CONS@).
maxCons :: Int
maxCons = 920

-- | Max number of real consequences per alternative (@MAX_COPA@).
maxCopa :: Int
maxCopa = 512

-- | Max number of nodes (real + intermediate) per alternative (@MAX_NOPA@).
maxNopa :: Int
maxNopa = maxCopa + maxCopa - 2

-- | Max number of statements in one base (@MAX_STMTS@).
maxStmts :: Int
maxStmts = 301

-- | Max number of terms in a user statement (@MAX_TERMS@).
maxTerms :: Int
maxTerms = 2

-- | @EPS@ in TCL.
eps :: Double
eps = 1.0e-8

-- | @EPS100@ in TCL.
eps100 :: Double
eps100 = 1.0e-6

-- | TCL kernel return codes (C: TCL_source/TCL.h). Only the non-OK ones.
data TclCode
  = TclInconsistent
  | TclInputError
  | TclTreeError
  | TclIllegalNode
  | TclTooManyAlts
  | TclTooManyCons
  | TclTooManyStmts
  | TclTooNarrowStmt
  | TclTooFewAlts
  | TclCorrupted
  | TclAttached
  | TclDetached
  deriving (Eq, Show, Enum, Bounded)

tclCodeValue :: TclCode -> Int
tclCodeValue c = case c of
  TclInconsistent  -> 1
  TclInputError    -> 2
  TclTreeError     -> 3
  TclIllegalNode   -> 4
  TclTooManyAlts   -> 5
  TclTooManyCons   -> 6
  TclTooManyStmts  -> 7
  TclTooNarrowStmt -> 8
  TclTooFewAlts    -> 9
  TclCorrupted     -> 10
  TclAttached      -> 11
  TclDetached      -> 12

-- | DTL return codes (C: DTL_source/DTL.h). Only those the port produces.
data DtlCode
  = DtlInputError
  | DtlTreeError
  | DtlConsOverflow
  | DtlStmtError
  | DtlAltOverflow
  | DtlNodeOverflow
  deriving (Eq, Show, Enum, Bounded)

dtlCodeValue :: DtlCode -> Int
dtlCodeValue c = case c of
  DtlInputError   -> -101
  DtlTreeError    -> -102
  DtlConsOverflow -> -111
  DtlStmtError    -> -116
  DtlAltOverflow  -> -118
  DtlNodeOverflow -> -119

-- | An API-level error: detected either by DTL itself or by the TCL kernel.
-- Kernel errors surface as @DTL_KERNEL_ERROR + tcl_rc@
-- (C: dtl_kernel_error, DTLinternal.c:319).
data Rc
  = Dtl DtlCode
  | Kernel TclCode
  deriving (Eq, Show)

-- | The integer the C API returns for this error.
toRcode :: Rc -> Int
toRcode (Dtl c)    = dtlCodeValue c
toRcode (Kernel t) = -100 + tclCodeValue t

-- | The C @max@ macro: @((a) >= (b) ? (a) : (b))@. Differs from 'max' on
-- signed zeros, which matters for bit-exact comparison with the C build.
cmax :: Double -> Double -> Double
cmax a b = if a >= b then a else b
{-# INLINE cmax #-}

-- | The C @min@ macro: @((a) <= (b) ? (a) : (b))@.
cmin :: Double -> Double -> Double
cmin a b = if a <= b then a else b
{-# INLINE cmin #-}
