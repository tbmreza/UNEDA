-- | Per-frame index maps between the four C indexing modes, built when a
-- frame is loaded.
--
-- Port of @init_global_tree@ and @tree_end@ (TCL_source/TCLframe.c:99-200).
-- In C these maps are process globals rebuilt on every attach; here they are
-- an immutable value per frame.
--
-- Modes (C: TCLinternal.h):
--
-- * A1: (alt, tree node)         * B1: @f@, all nodes of all alts, 1-based
-- * A2: (alt, real/im number)    * B2: @r@ (real) / @i@ (intermediate) over all alts
module Uneda.Index
  ( Index (..)
  , buildIndex
  , nVars
  , imVars
  , totVars
  , at2f
  , at2r
  , at2i
  , getRealIndex
  , getTotIndex
  ) where

import Control.Monad (forM_, when)
import Control.Monad.ST (ST)
import Data.Array
import Data.Array.ST (STUArray, newArray, readArray, runSTUArray, writeArray)
import Data.Array.Unboxed (UArray)
import qualified Data.Array.Unboxed as U

import Uneda.Tree
import Uneda.Types

data Index = Index
  { ixNAlts     :: !Int
  , ixNCons     :: !(UArray Int Int)          -- ^ real nodes per alt, @1..n@
  , ixImCons    :: !(UArray Int Int)          -- ^ intermediate nodes per alt
  , ixAltInx    :: !(UArray Int Int)          -- ^ @0..n@, cumulative real
  , ixImAltInx  :: !(UArray Int Int)          -- ^ @0..n@, cumulative intermediate
  , ixTotAltInx :: !(UArray Int Int)          -- ^ @0..n@, cumulative total
  , ixT2R       :: !(Array Int (UArray Int Int)) -- ^ per alt, node -> real no. (0 if im)
  , ixT2I       :: !(Array Int (UArray Int Int)) -- ^ per alt, node -> im no. (0 if real)
  , ixR2T       :: !(Array Int (UArray Int Int)) -- ^ per alt, real no. -> node
  , ixI2T       :: !(Array Int (UArray Int Int)) -- ^ per alt, im no. -> node
  , ixF2R       :: !(UArray Int Int)          -- ^ B1 -> r (0 if im)
  , ixF2I       :: !(UArray Int Int)          -- ^ B1 -> i (0 if real)
  , ixR2F       :: !(UArray Int Int)
  , ixI2F       :: !(UArray Int Int)
  , ixI2End     :: !(UArray Int Int)          -- ^ i -> B1 of last node in its subtree
  }
  deriving (Eq, Show)

nVars, imVars, totVars :: Index -> Int
nVars ix = ixAltInx ix U.! ixNAlts ix
imVars ix = ixImAltInx ix U.! ixNAlts ix
totVars ix = ixTotAltInx ix U.! ixNAlts ix

-- | A1 -> B1 (C macro @at2f@).
at2f :: Index -> Int -> Int -> Int
at2f ix a t = ixTotAltInx ix U.! (a - 1) + t
{-# INLINE at2f #-}

-- | A1 -> B2 real (C macro @at2r@).
at2r :: Index -> Int -> Int -> Int
at2r ix a t = ixAltInx ix U.! (a - 1) + (ixT2R ix ! a) U.! t

-- | A1 -> B2 intermediate (C macro @at2i@).
at2i :: Index -> Int -> Int -> Int
at2i ix a t = ixImAltInx ix U.! (a - 1) + (ixT2I ix ! a) U.! t

-- | @TCL_get_real_index@ (TCLframe.c:431): despite the name, A1 -> B1 with
-- a range check, 0 if out of range.
getRealIndex :: Index -> Int -> Int -> Int
getRealIndex ix a c
  | a < 1 || a > ixNAlts ix = 0
  | c < 1 || c > tot        = 0
  | otherwise               = base + c
  where
    base = ixTotAltInx ix U.! (a - 1)
    tot  = ixTotAltInx ix U.! a - base

-- | @TCL_get_tot_index@ (TCLframe.c:443): A2 real -> B1. Only defined for
-- @1 <= c <= n_cons(a)@; C reads stale data beyond that, here 0.
getTotIndex :: Index -> Int -> Int -> Int
getTotIndex ix a c
  | a < 1 || a > ixNAlts ix   = 0
  | c < 1 || c > ixNCons ix U.! a = 0
  | otherwise = ixTotAltInx ix U.! (a - 1) + (ixR2T ix ! a) U.! c

-- | @init_global_tree@: build the maps and check that every alternative is
-- numbered in pre-order (@tree_end@), else @TCL_TREE_ERROR@.
buildIndex :: Structure -> Either Rc Index
buildIndex s = do
  let n     = nAlts s
      trees = [altTree s a | a <- [1 .. n]]
      ims   = [length (filter (isIm t) [1 .. atTot t]) | t <- trees]
      res   = zipWith (\t i -> atTot t - i) trees ims
      cum   = scanl (+) 0
      altInx   = U.listArray (0, n) (cum res) :: UArray Int Int
      imAltInx = U.listArray (0, n) (cum ims) :: UArray Int Int
      totInx   = U.listArray (0, n) (zipWith (+) (cum res) (cum ims)) :: UArray Int Int
      perAlt f = listArray (1, n) (map f trees)
      -- A1 <-> A2 within each alternative
      t2r, t2i, r2t, i2t :: AltTree -> UArray Int Int
      t2r t = U.listArray (0, atTot t) (0 : numberBy (not . isIm t) [1 .. atTot t])
      t2i t = U.listArray (0, atTot t) (0 : numberBy (isIm t) [1 .. atTot t])
      r2t t = let ns = filter (not . isIm t) [1 .. atTot t] in U.listArray (0, length ns) (0 : ns)
      i2t t = let ns = filter (isIm t) [1 .. atTot t] in U.listArray (0, length ns) (0 : ns)
      -- B1 <-> B2 over all alternatives, in B1 order
      allNodes = [(a, j) | (a, t) <- zip [1 ..] trees, j <- [1 .. atTot t]]
      imAt (a, j) = isIm (altTree s a) j
      nTot = length allNodes
      f2r = U.listArray (0, nTot) (0 : numberBy (not . imAt) allNodes) :: UArray Int Int
      f2i = U.listArray (0, nTot) (0 : numberBy imAt allNodes) :: UArray Int Int
      r2f = U.listArray (0, sum res) (0 : [f | (f, x) <- zip [1 ..] allNodes, not (imAt x)])
      i2f = U.listArray (0, sum ims) (0 : [f | (f, x) <- zip [1 ..] allNodes, imAt x])
      ix0 = Index
        { ixNAlts = n
        , ixNCons = U.listArray (1, n) res
        , ixImCons = U.listArray (1, n) ims
        , ixAltInx = altInx
        , ixImAltInx = imAltInx
        , ixTotAltInx = totInx
        , ixT2R = perAlt t2r
        , ixT2I = perAlt t2i
        , ixR2T = perAlt r2t
        , ixI2T = perAlt i2t
        , ixF2R = f2r
        , ixF2I = f2i
        , ixR2F = r2f
        , ixI2F = i2f
        , ixI2End = U.listArray (0, 0) [0]
        }
  -- tree_end must reach the last node of every alternative
  forM_ (zip [1 ..] trees) $ \(a, t) ->
    when (fst (treeEnd t a ix0 0) /= atTot t) $ Left (Kernel TclTreeError)
  pure ix0 {ixI2End = i2end ix0 trees}

-- | Number the elements satisfying @p@ as 1, 2, ...; the others get 0.
numberBy :: (a -> Bool) -> [a] -> [Int]
numberBy p = go 1
  where
    go _ [] = []
    go k (x : xs)
      | p x       = k : go (k + 1) xs
      | otherwise = 0 : go k xs

-- | @tree_end@ (TCLframe.c:99): the last node of the subtree at @snode@ if
-- the subtree is numbered in pre-order, else 0. Also returns the
-- @(i, i2end)@ pairs it records for intermediate nodes.
treeEnd :: AltTree -> Int -> Index -> Int -> (Int, [(Int, Int)])
treeEnd t a ix snode = go (atDown t U.! snode) snode []
  where
    go 0 end acc = (end, acc)
    go c end acc
      | c /= end + 1 = (0, acc)
      | isIm t c =
          let (end', acc') = treeEnd t a ix c
              rec_ = (at2i ix a c, ixTotAltInx ix U.! (a - 1) + end')
          in go (atNext t U.! c) end' (rec_ : acc' ++ acc)
      | otherwise = go (atNext t U.! c) c acc

i2end :: Index -> [AltTree] -> UArray Int Int
i2end ix trees = runSTUArray $ do
  arr <- newArray (0, imVars ix) 0 :: ST s (STUArray s Int Int)
  forM_ (zip [1 ..] trees) $ \(a, t) ->
    forM_ (snd (treeEnd t a ix 0)) $ \(i, e) -> writeArray arr i e
  _ <- readArray arr 0
  pure arr
