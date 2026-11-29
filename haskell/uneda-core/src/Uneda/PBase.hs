{-# LANGUAGE ScopedTypeVariables #-}

-- | The probability base: interval statements, box and midpoint box,
-- consistency checking and hull computation.
--
-- Port of @load_P@ stages 1-2 (TCL_source/TCLpbase.c:428), i.e. box
-- formation, @calc_tree_hull@ and @calc_tree_mhull@, plus the base-changing
-- operations of TCL_source/TCLpframe.c with their exact rollback semantics.
--
-- Stage 3 of @load_P@ (mass point and @check_norm@) is not ported yet
-- (milestone M3), so 'loadP' accepts every base the C code accepts, plus the
-- rare ones that C rejects only in stage 3.
--
-- All per-node data is indexed by B1 (see "Uneda.Index").
module Uneda.PBase
  ( -- * Base contents
    PStmt (..)
  , PBase (..)
  , emptyPBase
    -- * Loading
  , PHull (..)
  , loadP
  , hullAt
    -- * Operations with C rollback semantics
  , PState (..)
  , newPState
  , addPStatement
  , setPBox
  , setPMbox
  ) where

import Control.Monad (forM)
import Control.Monad.ST (ST, runST)
import Data.Array.ST (STUArray, newArray, newListArray, readArray, writeArray)
import Data.Array.Unboxed (UArray)
import qualified Data.Array.Unboxed as U
import Data.Array.Unsafe (unsafeFreeze)
import Data.List (foldl')

import Uneda.Index
import Uneda.Tree
import Uneda.Types

-- | A user statement: terms @(alt, node (A1), sign)@ and bounds.
-- TCL only supports one term with sign @+1@.
data PStmt = PStmt
  { psTerms :: [(Int, Int, Int)]
  , psLo    :: !Double
  , psUp    :: !Double
  }
  deriving (Eq, Show)

-- | C: @struct base@ for probabilities.
data PBase = PBase
  { pbStmts :: [PStmt]                                     -- ^ in insertion order
  , pbBox   :: Maybe (UArray Int Double, UArray Int Double) -- ^ user box by B1
  , pbMidLo :: UArray Int Double                            -- ^ by B1; < 0 means none
  , pbMidUp :: UArray Int Double
  }
  deriving (Eq, Show)

emptyPBase :: Index -> PBase
emptyPBase ix = PBase [] Nothing none none
  where none = U.listArray (0, totVars ix) (replicate (totVars ix + 1) (-1))

-- | Results of a successful load, by B1. @L@ = local (conditional on the
-- parent), otherwise global.
data PHull = PHull
  { phLHullLo, phLHullUp   :: UArray Int Double
  , phHullLo, phHullUp     :: UArray Int Double
  , phLMhullLo, phLMhullUp :: UArray Int Double
  , phMhullLo, phMhullUp   :: UArray Int Double
  }
  deriving (Eq, Show)

-- | Hull bounds of node @(alt, node)@: global or local.
hullAt :: Index -> PHull -> Bool -> Int -> Int -> (Double, Double)
hullAt ix h global a t
  | global    = (phHullLo h U.! f, phHullUp h U.! f)
  | otherwise = (phLHullLo h U.! f, phLHullUp h U.! f)
  where f = at2f ix a t

type Arr s = STUArray s Int Double

-- | @load_P@ stages 1 and 2.
loadP :: Structure -> Index -> PBase -> Either TclCode PHull
loadP s ix pb = runST $ do
  let nt = totVars ix
      n  = nAlts s
  boxLo <- case pbBox pb of
    Just (lo, _) -> newListArray (0, nt) (U.elems lo)
    Nothing      -> newListArray (0, nt) (0 : replicate nt 0)
  boxUp <- case pbBox pb of
    Just (_, up) -> newListArray (0, nt) (U.elems up)
    Nothing      -> newListArray (0, nt) (0 : replicate nt 1)
  -- Stage 1: box formation (TCLpbase.c:461-505)
  st1 <- firstError (pbStmts pb) $ \st ->
    case psTerms st of
      [(a, t, sg)]
        | psLo st < 0 || psUp st < psLo st || psUp st > 1 -> pure (Just TclInputError)
        | a < 1 || a > n || t < 1 || t > atTot (altTree s a) -> pure (Just TclInputError)
        | sg /= 1 -> pure (Just TclInputError)
        | otherwise -> do
            let f = at2f ix a t
            bl <- readArray boxLo f
            bu <- readArray boxUp f
            let bl' = cmax bl (psLo st)
                bu' = cmin bu (psUp st)
            writeArray boxLo f bl'
            writeArray boxUp f bu'
            pure (if bu' - bl' < 0 then Just TclInconsistent else Nothing)
      _ -> pure (Just TclInputError)
  case st1 of
    Just e -> pure (Left e)
    Nothing -> do
      -- Stage 2a: tree hull (TCLpbase.c:510-512)
      lLo <- newArray (0, nt) 0
      lUp <- newArray (0, nt) 0
      gLo <- newArray (0, nt) 0
      gUp <- newArray (0, nt) 0
      ok1 <- allAlts n $ \a -> calcTreeHull ix (altTree s a) a boxLo boxUp lLo lUp gLo gUp 0 1 1
      if not ok1
        then pure (Left TclInconsistent)
        else do
          -- Load midbox (TCLpbase.c:515-555); all failures are INCONSISTENT
          mLo <- newArray (0, nt) 0
          mUp <- newArray (0, nt) 0
          okMid <- fmap and . forM [1 .. nt] $ \f -> do
            l <- readArray lLo f
            u <- readArray lUp f
            let ml = pbMidLo pb U.! f
                mu = pbMidUp pb U.! f
            if ml >= 0
              then
                if ml < l - eps || mu > u + eps || ml > mu
                  then pure False
                  else writeArray mLo f ml >> writeArray mUp f mu >> pure True
              else writeArray mLo f l >> writeArray mUp f u >> pure True
          if not okMid
            then pure (Left TclInconsistent)
            else do
              -- Stage 2b: tree mhull (TCLpbase.c:558-560)
              lmLo <- newArray (0, nt) 0
              lmUp <- newArray (0, nt) 0
              gmLo <- newArray (0, nt) 0
              gmUp <- newArray (0, nt) 0
              ok2 <- allAlts n $ \a -> calcTreeHull ix (altTree s a) a mLo mUp lmLo lmUp gmLo gmUp 0 1 1
              if not ok2
                then pure (Left TclInconsistent)
                else do
                  fmap Right $
                    PHull <$> freeze' lLo <*> freeze' lUp <*> freeze' gLo <*> freeze' gUp
                          <*> freeze' lmLo <*> freeze' lmUp <*> freeze' gmLo <*> freeze' gmUp
  where
    freeze' :: Arr s -> ST s (UArray Int Double)
    freeze' = unsafeFreeze

firstError :: [a] -> (a -> ST s (Maybe e)) -> ST s (Maybe e)
firstError [] _ = pure Nothing
firstError (x : xs) k = k x >>= maybe (firstError xs k) (pure . Just)

allAlts :: Int -> (Int -> ST s Bool) -> ST s Bool
allAlts n k = go 1
  where
    go a
      | a > n     = pure True
      | otherwise = k a >>= \ok -> if ok then go (a + 1) else pure False

-- | @calc_tree_hull@ / @calc_tree_mhull@ (TCLpbase.c:198-260): the same
-- algorithm over different input and output arrays.
calcTreeHull
  :: Index -> AltTree -> Int
  -> Arr s -> Arr s            -- ^ input box lo/up
  -> Arr s -> Arr s            -- ^ output local hull lo/up
  -> Arr s -> Arr s            -- ^ output global hull lo/up
  -> Int -> Double -> Double   -- ^ node, parent global lo/up
  -> ST s Bool
calcTreeHull ix t a inLo inUp oLLo oLUp oGLo oGUp snode pLo pUp = do
  let kids = [(c, at2f ix a c) | c <- children t snode]
  los <- mapM (readArray inLo . snd) kids
  ups <- mapM (readArray inUp . snd) kids
  let pmin = foldl' (+) 0 los
      pmax = foldl' (+) 0 ups
  if pmin > 1 + eps || pmax < 1 - eps
    then pure False
    else do
      let pmin' = cmin pmin 1
          pmax' = cmax pmax 1
          go [] = pure True
          go ((c, f) : rest) = do
            bl <- readArray inLo f
            bu <- readArray inUp f
            let l  = cmax bl (bu + 1 - pmax')
                u  = cmin bu (bl + 1 - pmin')
                gl = l * pLo
                gu = u * pUp
            writeArray oLLo f l
            writeArray oLUp f u
            writeArray oGLo f gl
            writeArray oGUp f gu
            ok <- if isIm t c
              then calcTreeHull ix t a inLo inUp oLLo oLUp oGLo oGUp c gl gu
              else pure True
            if ok then go rest else pure False
      go kids

------------------------------------------------------------------------------
-- Operations

-- | A base plus its loaded hull. 'Nothing' means the C frame became detached
-- (only if a rollback reload fails).
data PState = PState
  { pstBase :: PBase
  , pstHull :: Maybe PHull
  }
  deriving (Eq, Show)

-- | The state right after a frame is loaded with an empty base.
newPState :: Structure -> Index -> Either TclCode PState
newPState s ix = PState b . Just <$> loadP s ix b
  where b = emptyPBase ix

-- | Try a new base; on failure keep @fallback@ (reloaded) and report.
tryLoad :: Structure -> Index -> PBase -> PBase -> (Either Rc (), PState)
tryLoad s ix new fallback = case loadP s ix new of
  Right h -> (Right (), PState new (Just h))
  Left e  -> (Left (Kernel e), PState fallback (either (const Nothing) Just (loadP s ix fallback)))

-- | @DTL_add_P_statement@ -> @TCL_add_P_constraint@. On success returns the
-- new number of statements, as C does.
addPStatement :: Structure -> Index -> PStmt -> PState -> (Either Rc Int, PState)
addPStatement s ix st ps
  -- DTL: load_PV_stmt (DTLinternal.c:858) -> DTL_STMT_ERROR
  | any (\(_, _, sg) -> sg /= 1 && sg /= -1) (psTerms st) = (Left (Dtl DtlStmtError), ps)
  | lo < lolim || lo > 1 || up < 0 || up > 1 || up < lo = (Left (Dtl DtlStmtError), ps)
  -- TCL_add_P_constraint (TCLpframe.c:118)
  | length (pbStmts b) >= maxStmts = (Left (Kernel TclTooManyStmts), ps)
  | otherwise = case pstHull ps of
      Nothing -> (Right n', PState new Nothing)
      Just _  -> case tryLoad s ix new b of
        (Right (), ps') -> (Right n', ps')
        (Left e, ps')   -> (Left e, ps')
  where
    b     = pstBase ps
    lo    = psLo st
    up    = psUp st
    lolim = if length (psTerms st) == 1 then 0 else -1
    new   = b {pbStmts = pbStmts b ++ [st]}
    n'    = length (pbStmts new)

-- | @DTL_set_P_box@ -> @TCL_set_P_box@ (TCLpframe.c:388). Box by B1.
--
-- C quirk, kept: if the new box is inconsistent, the base is left with
-- /no/ box at all, not the previous one.
setPBox :: Structure -> Index -> (UArray Int Double, UArray Int Double) -> PState -> (Either Rc (), PState)
setPBox s ix box@(lo, up) ps
  | any bad [1 .. totVars ix] = (Left (Kernel TclInputError), ps)
  | otherwise = case pstHull ps of
      Nothing -> (Right (), PState new Nothing)
      Just _  -> tryLoad s ix new (b {pbBox = Nothing})
  where
    b   = pstBase ps
    new = b {pbBox = Just box}
    bad f = let l = lo U.! f; u = up U.! f in l < 0 || l > 1 || u < 0 || u > 1

-- | @DTL_set_P_mbox@ -> @TCL_set_P_mbox@ (TCLpframe.c:461). Midpoint box by
-- B1: @lo = -1@ clears an entry, @lo = -2@ leaves it unchanged.
setPMbox :: Structure -> Index -> (UArray Int Double, UArray Int Double) -> PState -> (Either Rc (), PState)
setPMbox s ix (lo, up) ps
  | any bad [1 .. nt] = (Left (Kernel TclInputError), ps)
  | otherwise = case pstHull ps of
      Nothing -> (Right (), PState new Nothing)
      Just _  -> tryLoad s ix new b
  where
    nt = totVars ix
    b  = pstBase ps
    bad f =
      let l = lo U.! f; u = up U.! f
      in (l < 0 || l > 1 || u < 0 || u > 1) && l /= -1 && l /= -2
    new = b
      { pbMidLo = U.listArray (0, nt) (pbMidLo b U.! 0 : [if lo U.! f > -2 then lo U.! f else pbMidLo b U.! f | f <- [1 .. nt]])
      , pbMidUp = U.listArray (0, nt) (pbMidUp b U.! 0 : [if lo U.! f > -2 then up U.! f else pbMidUp b U.! f | f <- [1 .. nt]])
      }
