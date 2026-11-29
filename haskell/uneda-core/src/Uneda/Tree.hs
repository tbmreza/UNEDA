-- | Frame structure: consequence trees per alternative, and their creation.
--
-- A faithful port of PS-frame creation:
--
-- * DTL: @DTL_new_PS_flat_frame@, @DTL_new_PS_tree_frame@ and
--   @dtl2tcl_tree@ / @dtl2tcl_dlevel@ (DTL_source/DTLframe.c)
-- * TCL: @TCL_create_flat_frame@, @TCL_create_tree_frame@ and
--   @lonely_im_child@ (TCL_source/TCLframe.c)
--
-- Structural checks that the C code defers to frame /loading/
-- (@tree_end@ in @init_global_tree@) live in "Uneda.Index".
--
-- Known, deliberate divergences from C, all on inputs where the C behaviour
-- is undefined or depends on history:
--
-- * Cyclic trees: C recurses forever; here 'DtlTreeError'.
-- * Node numbers beyond 'maxNopa': C writes out of bounds; here 'DtlTreeError'.
-- * Node numbers @1..n@ not visited by the walk: C uses stale values left in
--   static arrays by earlier calls; here they read as @next = down = 0@.
module Uneda.Tree
  ( -- * Trees
    XNode (..)
  , emptyXNode
  , AltTree (..)
  , Structure (..)
  , nAlts
  , altTree
  , children
  , isIm
    -- * Frame creation
  , newPSFlatFrame
  , newPSTreeFrame
  ) where

import Control.Monad (forM, forM_, when)
import Data.Array
import Data.Array.Unboxed (UArray)
import qualified Data.Array.Unboxed as U
import Data.Char (toUpper)
import qualified Data.IntMap.Strict as IM

import Uneda.Types

-- | A user tree node (C: @ttnode@): type @'C'@ consequence, @'D'@/@'F'@
-- decision, @'E'@ event; @next@ is the next sibling, @down@ the first child,
-- 0 meaning none.
data XNode = XNode
  { xType :: !Char
  , xNext :: !Int
  , xDown :: !Int
  }
  deriving (Eq, Show)

-- | An all-zero node, as found in unused slots of a C @ta_tree@.
emptyXNode :: XNode
emptyXNode = XNode '\0' 0 0

-- | One alternative's tree in TCL form. Node 0 is the implicit root, nodes
-- are @1..atTot@; @atNext ! 0 == 0@ and @atDown ! 0 == 1@.
data AltTree = AltTree
  { atTot  :: !Int
  , atNext :: !(UArray Int Int)
  , atDown :: !(UArray Int Int)
  }
  deriving (Eq, Show)

-- | A PS frame structure (C: the tree part of @struct d_frame@).
data Structure = Structure
  { stAlts :: !(Array Int AltTree) -- ^ indexed @1..n_alts@
  , stTree :: !Bool                -- ^ has intermediate nodes
  }
  deriving (Eq, Show)

nAlts :: Structure -> Int
nAlts = snd . bounds . stAlts

altTree :: Structure -> Int -> AltTree
altTree s a = stAlts s ! a

-- | Safe array read: out-of-range nodes read as 0 (see module notes).
at :: UArray Int Int -> Int -> Int
at arr i
  | i >= lo && i <= hi = arr U.! i
  | otherwise          = 0
  where (lo, hi) = U.bounds arr

-- | Children of a node, in sibling order (C: @for (t=down[s]; t; t=next[t])@).
-- Only for validated trees; on a cyclic tree this does not terminate.
children :: AltTree -> Int -> [Int]
children t s = go (atDown t `at` s)
  where
    go 0 = []
    go c = c : go (atNext t `at` c)

-- | Is this node intermediate (has children)?
isIm :: AltTree -> Int -> Bool
isIm t n = (atDown t `at` n) /= 0

mkAltTree :: Int -> [Int] -> [Int] -> AltTree
mkAltTree tot nexts downs =
  AltTree
    { atTot  = tot
    , atNext = U.listArray (0, tot) (0 : nexts)
    , atDown = U.listArray (0, tot) (1 : downs)
    }

------------------------------------------------------------------------------
-- Flat frames

-- | @DTL_new_PS_flat_frame@: one list entry per alternative, giving its
-- number of consequences.
newPSFlatFrame :: [Int] -> Either Rc Structure
newPSFlatFrame nCons = do
  let n = length nCons
  -- DTL checks (DTLframe.c:205-210)
  when (n > maxAlts) $ Left (Dtl DtlAltOverflow)
  when (any (> maxCopa) nCons) $ Left (Dtl DtlConsOverflow)
  -- TCL_create_flat_frame (TCLframe.c:203)
  when (n < 2) $ Left (Kernel TclTooFewAlts)
  forM_ nCons $ \c -> do
    when (c < 1) $ Left (Kernel TclInputError)
    when (c > maxCopa) $ Left (Kernel TclTooManyCons)
  when (sum nCons > maxCons) $ Left (Kernel TclTooManyCons)
  let flat c = mkAltTree c [if j < c then j + 1 else 0 | j <- [1 .. c]] (replicate c 0)
  pure Structure
    { stAlts = listArray (1, n) (map flat nCons)
    , stTree = False
    }

------------------------------------------------------------------------------
-- Tree frames

-- | @DTL_new_PS_tree_frame@: per alternative, the declared node count
-- (@n_nodes[i]@) and the user nodes @1, 2, ...@ (C: @xtree[i][1..]@).
-- Slots missing from the list read as 'emptyXNode'. Node 0 (the root) is
-- always set to @('D', next 0, down 1)@, as in C.
newPSTreeFrame :: [(Int, [XNode])] -> Either Rc Structure
newPSTreeFrame alts = do
  let n = length alts
  -- DTL checks (DTLframe.c:265-276)
  when (n > maxAlts) $ Left (Dtl DtlAltOverflow)
  when (any ((> maxNopa) . fst) alts) $ Left (Dtl DtlNodeOverflow)
  -- DTL: convert each alternative's tree (DTLframe.c:282-305)
  rows <- forM alts $ \(nNodes, xs) -> do
    let xarr = listArray (1, length xs) xs :: Array Int XNode
        node 0 = XNode 'D' 0 1
        node k
          | k >= 1 && k <= length xs = xarr ! k
          | otherwise                = emptyXNode
    (lastNode, visited, reCons) <-
      maybe (Left (Dtl DtlTreeError)) Right (dtl2tcl node)
    when (lastNode /= nNodes) $ Left (Dtl DtlTreeError)
    when (reCons > maxCopa) $ Left (Dtl DtlConsOverflow)
    let get k = IM.findWithDefault (0, 0) k visited
    pure (nNodes, map (fst . get) [1 .. nNodes], map (snd . get) [1 .. nNodes])
  -- TCL_create_tree_frame (TCLframe.c:263)
  when (n < 2) $ Left (Kernel TclInputError)
  counts <- forM rows $ \(tot, nexts, downs) -> do
    when (tot > maxNopa) $ Left (Kernel TclInputError)
    let imC     = length (filter (/= 0) downs)
        maxNext = maximum (1 : nexts)
    when (tot /= maxNext) $ Left (Kernel TclTreeError)
    pure (tot - imC, imC)
  forM_ counts $ \(re, _) -> do
    when (re < 1) $ Left (Kernel TclInputError)
    when (re > maxCopa) $ Left (Kernel TclTooManyCons)
  when (sum (map fst counts) > maxCons) $ Left (Kernel TclTooManyCons)
  let trees = [mkAltTree tot nexts downs | (tot, nexts, downs) <- rows]
  forM_ trees $ \t -> when (lonelyImChild t 0) $ Left (Kernel TclTreeError)
  pure Structure
    { stAlts = listArray (1, n) trees
    , stTree = sum (map snd counts) > 0
    }

data Level = EventLevel | DecisionLevel

-- | @dtl2tcl_tree@ from the root: returns the last real node reached (the C
-- return value), the next/down of every visited node, and the number of
-- real nodes. 'Nothing' is @DTL_TREE_ERROR@.
dtl2tcl :: (Int -> XNode) -> Maybe (Int, IM.IntMap (Int, Int), Int)
dtl2tcl node = walk EventLevel 0 (IM.empty, 0)
  where
    walk lvl snode acc = go (xDown (node snode)) (-1) acc
      where
        go 0 lastNode (vis, re) = Just (lastNode, vis, re)
        go t _ (vis, re)
          | t < 0 || t > maxNopa = Nothing
          | IM.member t vis      = Nothing -- cycle (C: no termination)
          | otherwise =
              let nd   = node t
                  vis' = IM.insert t (xNext nd, xDown nd) vis
                  ty   = toUpper (xType nd)
                  sub l = do
                    (lastSub, vis'', re') <- walk l t (vis', re)
                    go (xNext nd) lastSub (vis'', re')
              in if xDown nd /= 0
                   then case lvl of
                     EventLevel
                       | ty == 'E'              -> sub EventLevel
                       | ty == 'D' || ty == 'F' -> sub DecisionLevel
                       | otherwise              -> Nothing
                     DecisionLevel
                       | ty == 'E'              -> sub EventLevel
                       | otherwise              -> Nothing
                   else go (xNext nd) t (vis', re + 1)

-- | @lonely_im_child@ (TCLframe.c:123): an intermediate node without
-- siblings anywhere below @s@.
lonelyImChild :: AltTree -> Int -> Bool
lonelyImChild t s =
  let t1     = atDown t `at` s
      lonely = t1 /= 0 && isIm t t1 && (atNext t `at` t1) == 0
  in lonely || any (\c -> isIm t c && lonelyImChild t c) (childrenSafe t s)

-- | 'children' with a cycle guard, for not-yet-validated trees.
childrenSafe :: AltTree -> Int -> [Int]
childrenSafe t s = go IM.empty (atDown t `at` s)
  where
    go _ 0 = []
    go seen c
      | IM.member c seen = []
      | otherwise        = c : go (IM.insert c () seen) (atNext t `at` c)
