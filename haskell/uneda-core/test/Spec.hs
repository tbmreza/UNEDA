-- | Hand-derived unit tests for uneda-core. These do not use the C build;
-- the differential suite in uneda-oracle does that.
{-# OPTIONS_GHC -Wno-incomplete-uni-patterns #-}
module Main (main) where

import Data.Array.Unboxed (UArray)
import qualified Data.Array.Unboxed as U
import Test.Hspec

import Uneda

main :: IO ()
main = hspec $ do
  describe "newPSFlatFrame (DTL_new_PS_flat_frame)" $ do
    it "accepts a valid frame" $
      fmap nAlts (newPSFlatFrame [2, 3]) `shouldBe` Right 2
    it "needs two alternatives (TCL_TOO_FEW_ALTS = -91)" $ do
      rc (newPSFlatFrame []) `shouldBe` Just (-91)
      rc (newPSFlatFrame [3]) `shouldBe` Just (-91)
    it "needs a consequence per alternative (kernel input error = -98)" $
      rc (newPSFlatFrame [2, 0]) `shouldBe` Just (-98)
    it "limits consequences per alternative (DTL_CONS_OVERFLOW)" $
      rc (newPSFlatFrame [2, maxCopa + 1]) `shouldBe` Just (-111)
    it "limits total consequences (kernel TOO_MANY_CONS = -94)" $
      rc (newPSFlatFrame [512, 512]) `shouldBe` Just (-94)
    it "limits alternatives (DTL_ALT_OVERFLOW)" $
      rc (newPSFlatFrame (replicate (maxAlts + 1) 1)) `shouldBe` Just (-118)

  describe "newPSTreeFrame (DTL_new_PS_tree_frame)" $ do
    -- alt: 1:E{2,3}, 4 leaf
    let good = (4, [XNode 'E' 4 2, XNode 'C' 3 0, XNode 'C' 0 0, XNode 'C' 0 0])
    it "accepts a pre-order event tree and loads it" $ do
      let Right s = newPSTreeFrame [good, good]
      stTree s `shouldBe` True
      fmap totVars (buildIndex s) `shouldBe` Right 8
    it "rejects a wrong node count (DTL_TREE_ERROR)" $
      rc (newPSTreeFrame [good, (5, snd good)]) `shouldBe` Just (-102)
    it "rejects a decision node directly under a decision node" $ do
      let dd = (4, [XNode 'D' 4 2, XNode 'C' 3 0, XNode 'C' 0 0, XNode 'C' 0 0])
          dUnderD = (5, [XNode 'D' 0 2, XNode 'D' 5 3, XNode 'C' 4 0, XNode 'C' 0 0, XNode 'C' 0 0])
      rc (newPSTreeFrame [good, dd]) `shouldBe` Nothing
      rc (newPSTreeFrame [good, dUnderD]) `shouldBe` Just (-102)
    it "rejects a lonely intermediate node (kernel tree error = -97)" $ do
      -- root's only child is intermediate
      let lonely = (3, [XNode 'E' 0 2, XNode 'C' 3 0, XNode 'C' 0 0])
      rc (newPSTreeFrame [good, lonely]) `shouldBe` Just (-97)
    it "quirk: a single real child is only rejected if it is the last node" $ do
      -- 1:E{2}, 3 leaf: accepted (max next = 3 = tot)
      let single = (3, [XNode 'E' 3 2, XNode 'C' 0 0, XNode 'C' 0 0])
          -- 1 leaf, 2:E{3}: rejected (max next = 2 /= 3)
          singleLast = (3, [XNode 'C' 2 0, XNode 'E' 0 3, XNode 'C' 0 0])
      rc (newPSTreeFrame [good, single]) `shouldBe` Nothing
      rc (newPSTreeFrame [good, singleLast]) `shouldBe` Just (-97)
    it "defers the pre-order check to loading (tree_end)" $ do
      -- good tree with nodes 2 and 3 swapped: 1:E{3,2}, 4 leaf
      let swapped = (4, [XNode 'E' 4 3, XNode 'C' 0 0, XNode 'C' 2 0, XNode 'C' 0 0])
          Right s = newPSTreeFrame [good, swapped]
      either (Just . toRcode) (const Nothing) (buildIndex s) `shouldBe` Just (-97)

  describe "Index" $ do
    let Right s = newPSTreeFrame [(4, [XNode 'E' 4 2, XNode 'C' 3 0, XNode 'C' 0 0, XNode 'C' 0 0]), (2, [XNode 'C' 2 0, XNode 'C' 0 0])]
        Right ix = buildIndex s
    it "maps A1 to B1" $ map (uncurry (at2f ix)) [(1, 1), (1, 4), (2, 1), (2, 2)] `shouldBe` [1, 4, 5, 6]
    it "numbers real and intermediate nodes separately" $ do
      (nVars ix, imVars ix) `shouldBe` (5, 1)
      map (uncurry (at2r ix)) [(1, 2), (1, 3), (1, 4), (2, 2)] `shouldBe` [1, 2, 3, 5]
      at2i ix 1 1 `shouldBe` 1
    it "records the end of each intermediate subtree" $ ixI2End ix U.! 1 `shouldBe` 3
    it "TCL_get_tot_index maps real numbers to B1" $
      map (uncurry (getTotIndex ix)) [(1, 1), (1, 3), (2, 2), (2, 3)] `shouldBe` [2, 4, 6, 0]

  describe "loadP: consistency and hull" $ do
    let Right s3 = newPSFlatFrame [3, 2]
        Right ix3 = buildIndex s3
        boxOf = mkBox ix3
    it "computes the local hull from sibling sums" $ do
      -- p1 [0,1], p2 [.3,.5], p3 [.1,.2]: pmin = .4, pmax = 1.7
      -- p1 = [max(0, 1+1-1.7), min(1, 0+1-.4)] = [.3, .6]
      let Right h = loadP s3 ix3 (emptyPBase ix3) {pbBox = Just (boxOf [((1, 1), (0, 1)), ((1, 2), (0.3, 0.5)), ((1, 3), (0.1, 0.2))])}
      hullAt ix3 h False 1 1 `shouldApprox` (0.3, 0.6)
      hullAt ix3 h False 1 2 `shouldApprox` (0.3, 0.5)
      hullAt ix3 h False 1 3 `shouldApprox` (0.1, 0.2)
      hullAt ix3 h False 2 1 `shouldApprox` (0, 1)
    it "rejects lower bounds summing above one" $
      loadP s3 ix3 (emptyPBase ix3) {pbBox = Just (boxOf [((1, 1), (0.6, 1)), ((1, 2), (0.5, 1))])}
        `shouldBe` Left TclInconsistent
    it "intersects statements with the box" $ do
      let b = (emptyPBase ix3) {pbStmts = [PStmt [(2, 1, 1)] 0.2 0.4, PStmt [(2, 1, 1)] 0.3 0.9]}
          Right h = loadP s3 ix3 b
      hullAt ix3 h False 2 1 `shouldApprox` (0.3, 0.4)
      hullAt ix3 h False 2 2 `shouldApprox` (0.6, 0.7)
    it "rejects disjoint statements" $
      loadP s3 ix3 (emptyPBase ix3) {pbStmts = [PStmt [(2, 1, 1)] 0.1 0.2, PStmt [(2, 1, 1)] 0.3 0.4]}
        `shouldBe` Left TclInconsistent
    it "rejects two-term and negative-sign statements (input error)" $ do
      loadP s3 ix3 (emptyPBase ix3) {pbStmts = [PStmt [(1, 1, 1), (1, 2, 1)] 0 1]} `shouldBe` Left TclInputError
      loadP s3 ix3 (emptyPBase ix3) {pbStmts = [PStmt [(1, 1, -1)] 0 1]} `shouldBe` Left TclInputError
    it "scales the global hull by the parent's hull" $ do
      -- 1:E{2,3}, 4 leaf; p(1) = [.5,.5] => children global [0,.5]
      let Right st = newPSTreeFrame [(4, [XNode 'E' 4 2, XNode 'C' 3 0, XNode 'C' 0 0, XNode 'C' 0 0]), (2, [XNode 'C' 2 0, XNode 'C' 0 0])]
          Right ixt = buildIndex st
          Right h = loadP st ixt (emptyPBase ixt) {pbStmts = [PStmt [(1, 1, 1)] 0.5 0.5]}
      hullAt ixt h True 1 2 `shouldApprox` (0, 0.5)
      hullAt ixt h False 1 2 `shouldApprox` (0, 1)
      hullAt ixt h True 1 4 `shouldApprox` (0.5, 0.5)
    it "rejects a midpoint outside the hull" $ do
      let mid = mkBox ix3 [((1, 1), (0.95, 0.95))]
          b = (emptyPBase ix3) {pbStmts = [PStmt [(1, 1, 1)] 0 0.9], pbMidLo = fst mid, pbMidUp = snd mid}
      loadP s3 ix3 b `shouldBe` Left TclInconsistent

  describe "operations (rollback semantics)" $ do
    let Right s = newPSFlatFrame [2, 2]
        Right ix = buildIndex s
        Right ps0 = newPState s ix
    it "rolls back an inconsistent statement" $ do
      let (r1, ps1) = addPStatement s ix (PStmt [(1, 1, 1)] 0.7 0.8) ps0
          (r2, ps2) = addPStatement s ix (PStmt [(1, 2, 1)] 0.5 0.6) ps1
      r1 `shouldBe` Right 1
      fmap (const ()) r2 `shouldBe` Left (Kernel TclInconsistent)
      ps2 `shouldBe` ps1
    it "rejects statement bounds at the DTL level (DTL_STMT_ERROR)" $
      either (Just . toRcode) (const Nothing) (fst (addPStatement s ix (PStmt [(1, 1, 1)] 0.5 0.4) ps0)) `shouldBe` Just (-116)
    it "quirk: an inconsistent box discards the previous box" $ do
      let good = mkBox ix [((1, 1), (0.2, 0.3))]
          bad = mkBox ix [((1, 1), (0.8, 1)), ((1, 2), (0.8, 1))]
          (Right (), ps1) = setPBox s ix good ps0
          (r, ps2) = setPBox s ix bad ps1
      r `shouldBe` Left (Kernel TclInconsistent)
      pbBox (pstBase ps1) `shouldBe` Just good
      pbBox (pstBase ps2) `shouldBe` Nothing
  where
    rc :: Either Rc a -> Maybe Int
    rc = either (Just . toRcode) (const Nothing)

-- | A box by B1 from (alt,node) -> (lo,up); unspecified entries [0,1].
mkBox :: Index -> [((Int, Int), (Double, Double))] -> (UArray Int Double, UArray Int Double)
mkBox ix entries =
  ( U.accumArray (\_ v -> v) 0 (0, nt) [(at2f ix a t, l) | ((a, t), (l, _)) <- entries]
  , U.accumArray (\_ v -> v) 1 (0, nt) ((0, 0) : [(at2f ix a t, u) | ((a, t), (_, u)) <- entries])
  )
  where nt = totVars ix

shouldApprox :: (Double, Double) -> (Double, Double) -> Expectation
shouldApprox got@(a, b) want@(c, d)
  | abs (a - c) < 1e-12 && abs (b - d) < 1e-12 = pure ()
  | otherwise = expectationFailure (show got ++ " /= " ++ show want)
