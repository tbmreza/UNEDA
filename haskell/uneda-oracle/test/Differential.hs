-- | Differential tests: uneda-core against the C reference build.
--
-- Every property drives the same input through both implementations and
-- requires identical return codes and bit-identical numbers.
--
-- Number of cases per property: env UNEDA_DIFF_TESTS (default 2000).
{-# OPTIONS_GHC -Wno-incomplete-uni-patterns #-}
module Main (main) where

import Control.Exception (finally)
import Control.Monad (forM, unless, when)
import qualified Data.Array.Unboxed as U
import Data.List (sortOn)
import System.Environment (lookupEnv)
import System.Exit (exitFailure)
import Test.QuickCheck

import Uneda
import Uneda.Oracle

main :: IO ()
main = do
  r <- cInit
  when (r /= 0) $ putStrLn ("DTL_init failed: " ++ show r) >> exitFailure
  n <- maybe 2000 read <$> lookupEnv "UNEDA_DIFF_TESTS"
  let args = stdArgs {maxSuccess = n, maxDiscardRatio = 100}
  rs <- forM properties $ \(name, p) -> do
    putStrLn ("== " ++ name)
    quickCheckWithResult args p
  unless (all isSuccess rs) exitFailure

properties :: [(String, Property)]
properties =
  [ ("M1 flat frames: create, load, index maps", prop_flat)
  , ("M1 tree frames: create, load, index maps", prop_tree)
  , ("M2 P base: operations and hulls", prop_pbase)
  ]

-- | Run a check that leaves the C frame state clean, and turn its outcome
-- into a property.
checked :: IO (Either String [String]) -> Property
checked act = ioProperty $ do
  res <- act `finally` cCleanup
  pure $ case res of
    Left err -> counterexample err False
    Right ls -> tabulate "outcome" ls True

rcOf :: Either Rc a -> Int
rcOf = either toRcode (const 0)

------------------------------------------------------------------------------
-- M1: frame creation, loading and index maps

prop_flat :: Property
prop_flat = forAll genFlat $ \cs ->
  checked $ do
    c <- cNewFlat cs
    compareFrame (newPSFlatFrame cs) c

prop_tree :: Property
prop_tree = forAll genTreeFrame $ \alts ->
  checked $ do
    c <- cNewTree [(n, [(xType x, xNext x, xDown x) | x <- xs]) | (n, xs) <- alts]
    compareFrame (newPSTreeFrame alts) c

compareFrame :: Either Rc Structure -> Int -> IO (Either String [String])
compareFrame hs cRc
  | cRc /= rcOf hs = pure (Left ("create rc: C " ++ show cRc ++ ", hs " ++ show hs))
  | otherwise = case hs of
      Left e -> pure (Right ["create " ++ show e])
      Right s -> do
        cL <- cLoad
        let hix = buildIndex s
        if cL /= rcOf hix
          then pure (Left ("load rc: C " ++ show cL ++ ", hs " ++ show (rcOf hix)))
          else case hix of
            Left e -> pure (Right ["load " ++ show e])
            Right ix -> do
              let n = nAlts s
                  tot a = if a >= 1 && a <= n then atTot (altTree s a) else 2
                  realQs = [(a, c) | a <- [0 .. n + 1], c <- [0 .. tot a + 1]]
                  totQs = [(a, c) | a <- [1 .. n], c <- [1 .. ixNCons ix U.! a]]
              rs <- forM realQs $ \(a, c) -> (\r -> ("real", a, c, r, getRealIndex ix a c)) <$> cRealIndex a c
              ts <- forM totQs $ \(a, c) -> (\r -> ("tot", a, c, r, getTotIndex ix a c)) <$> cTotIndex a c
              pure $ case [q | q@(_, _, _, r, h) <- rs ++ ts, r /= h] of
                [] -> Right [if stTree s then "loaded tree" else "loaded flat"]
                bad -> Left ("index mismatch (kind, alt, cons, C, hs): " ++ show (take 5 bad))

genFlat :: Gen [Int]
genFlat = frequency
  [ (1, elements [[], [2], [0, 1]])
  , (12, do n <- choose (2, 6); vectorOf n genCons)
  , (1, pure (replicate (maxAlts + 1) 1))
  , (1, pure [maxCopa, maxCopa])
  ]
  where
    genCons = frequency [(20, choose (1, 6)), (1, choose (-1, 0)), (1, pure (maxCopa + 1))]

-- | A user tree shape. Built in pre-order, so it is valid unless mutated
-- (except for lonely intermediate nodes, which the shape allows on purpose).
data Rose = Leaf | Inner Char [Rose]

genKids :: Bool -> Int -> Gen [Rose]
genKids underD depth = do
  k <- frequency [(1, pure 1), (6, choose (2, 3)), (1, pure 4)]
  vectorOf k (genRose underD depth)

genRose :: Bool -> Int -> Gen Rose
genRose underD depth
  | depth <= 0 = pure Leaf
  | otherwise = frequency $
      [(4, pure Leaf), (2, Inner 'E' <$> genKids False (depth - 1))]
        ++ [(2, Inner 'D' <$> genKids True (depth - 1)) | not underD]

-- | Pre-order numbering from 1: (node count, nodes 1..n).
flatten :: [Rose] -> (Int, [XNode])
flatten roots = (end - 1, map snd (sortOn fst nodes))
  where
    (end, nodes) = number 1 roots
    number k [] = (k, [])
    number k (r : rs) =
      let (kAfter, sub, ty, down) = case r of
            Leaf -> (k + 1, [], 'C', 0)
            Inner t ch -> let (k', ns) = number (k + 1) ch in (k', ns, t, k + 1)
          (kEnd, rest) = number kAfter rs
          next = if null rs then 0 else kAfter
      in (kEnd, (k, XNode ty next down) : sub ++ rest)

genAltTree :: Gen (Int, [XNode])
genAltTree = do
  depth <- choose (0, 3)
  flatten <$> genKids False depth

-- | Mutations that keep every node 1..n reachable and acyclic, so the C
-- behaviour is deterministic (see Uneda.Tree module notes).
mutate :: (Int, [XNode]) -> Gen (Int, [XNode])
mutate (n, xs) = frequency $
  [ (8, pure (n, xs))
  , (1, (\d -> (max 0 (n + d), xs)) <$> elements [-1, 1])
  , (1, retype <$> choose (1, n) <*> elements "DEFX")
  ]
    ++ [ (3, retype <$> elements inner <*> elements "DEFX") | not (null inner) ]
    ++ [ (3, swap <$> choose (2, n) <*> choose (2, n)) | n >= 3 ]
  where
    inner = [j | (j, x) <- zip [1 ..] xs, xDown x /= 0]
    retype k c = (n, [if j == k then x {xType = c} else x | (j, x) <- zip [1 ..] xs])
    swap a b =
      let sigma k | k == a = b | k == b = a | otherwise = k
          relabel x = x {xNext = sigma (xNext x), xDown = sigma (xDown x)}
          byOld = zip [1 ..] xs
      in (n, [relabel x | j <- [1 .. n], (k, x) <- byOld, sigma k == j])

genTreeFrame :: Gen [(Int, [XNode])]
genTreeFrame = do
  n <- frequency [(1, elements [0, 1]), (12, choose (2, 4))]
  vectorOf n (genAltTree >>= mutate)

------------------------------------------------------------------------------
-- M2: probability base operations and hulls

data Op
  = OBox [(Double, Double)]
  | OMbox [(Double, Double)]
  | OStmt [(Int, Int, Int)] Double Double
  deriving (Show)

data PCase = PCase
  { pcFrame :: Either [Int] [(Int, [XNode])]
  , pcOps   :: [Op]
  }
  deriving (Show)

prop_pbase :: Property
prop_pbase = forAll genPCase $ \pc -> checked (runPCase pc)

structureOf :: Either [Int] [(Int, [XNode])] -> Either Rc Structure
structureOf = either newPSFlatFrame newPSTreeFrame

genPCase :: Gen PCase
genPCase = do
  fr <- (Left <$> (choose (2, 4) >>= \n -> vectorOf n (choose (1, 5))))
    `orElse` (Right <$> (choose (2, 3) >>= \n -> vectorOf n genAltTree))
  case structureOf fr >>= \s -> (,) s <$> buildIndex s of
    Left _ -> genPCase
    Right (s, ix) -> do
      p <- genPoint s ix
      k <- choose (1, 8)
      PCase fr <$> vectorOf k (genOp s ix p)
  where
    orElse a b = oneof [a, b]

-- | A hidden local probability per B1 node, normalised in every sibling group.
genPoint :: Structure -> Index -> Gen (U.UArray Int Double)
genPoint s ix = do
  groups <- forM [(a, sn) | a <- [1 .. nAlts s], sn <- 0 : filter (isIm (altTree s a)) [1 .. atTot (altTree s a)]] $ \(a, sn) -> do
    let kids = children (altTree s a) sn
    ws <- forM kids $ \_ -> frequency [(1, pure 0), (8, choose (0.01, 1))]
    let ws' = if sum ws == 0 then map (const 1) ws else ws
        tw = sum ws'
    pure [(at2f ix a c, w / tw) | (c, w) <- zip kids ws']
  pure (U.array (0, totVars ix) ((0, 0) : concat groups))

genIv :: Double -> Gen (Double, Double)
genIv p = frequency
  [ (6, do a <- spread; b <- spread; pure (max 0 (p - a), min 1 (p + b)))
  , (1, pure (p, p))
  , (1, do x <- choose (0, 1); y <- choose (0, 1); pure (min x y, max x y))
  , (1, pure (0, 1))
  ]
  where spread = frequency [(1, pure 0), (3, choose (0, 0.1)), (2, choose (0, 0.5))]

genOp :: Structure -> Index -> U.UArray Int Double -> Gen Op
genOp s ix p = frequency [(2, genBox), (1, genTight), (2, genMbox), (5, genStmt)]
  where
    nt = totVars ix
    fs = [1 .. nt]
    spoil xs = frequency
      [ (19, pure xs)
      , (1, do k <- choose (0, nt - 1); v <- elements [-0.5, 1.5]
               pure [if j == k then (v, snd x) else x | (j, x) <- zip [0 ..] xs])
      ]
    genBox = OBox <$> (mapM (genIv . (p U.!)) fs >>= spoil)
    -- A box whose bounds in one sibling group sum to 1 +- d, d straddling
    -- the EPS (1e-8) and EPS100 (1e-6) tolerances.
    genTight = do
      a <- choose (1, nAlts s)
      let t = altTree s a
      sn <- elements (0 : filter (isIm t) [1 .. atTot t])
      let grp = [at2f ix a c | c <- children t sn]
      d <- elements [-1e-5, -3e-7, -3e-9, 0, 3e-9, 3e-7, 1e-5]
      onLo <- arbitrary
      victim <- elements grp
      let entry f
            | f `notElem` grp = (0, 1)
            | onLo = (cl (q + (if f == victim then d else 0)), 1)
            | otherwise = (0, cl (q + (if f == victim then d else 0)))
            where q = p U.! f
          cl = max 0 . min 1
      pure (OBox (map entry fs))
    genMbox = OMbox <$> (mapM mid fs >>= spoil)
    mid f = frequency
      [ (3, pure (-2, -2))
      , (1, pure (-1, -1))
      , (3, do a <- choose (0, 0.05); b <- choose (0, 0.05)
               let q = p U.! f in pure (max 0 (q - a), min 1 (q + b)))
      ]
    genStmt = do
      a <- choose (1, nAlts s)
      t <- choose (1, atTot (altTree s a))
      (lo, up) <- genIv (p U.! at2f ix a t)
      terms <- frequency
        [ (30, pure [(a, t, 1)])
        , (1, pure [(a, t, -1)])
        , (1, pure [(a, t, 0)])
        , (1, pure [(a, t, 1), (a, t, 1)])
        , (1, elements [[(a, atTot (altTree s a) + 1, 1)], [(nAlts s + 1, 1, 1)], [(a, 0, 1)]])
        ]
      (lo', up') <- frequency [(30, pure (lo, up)), (1, pure (up + 0.1, lo)), (1, pure (lo, 1.5)), (1, pure (-0.2, up))]
      pure (OStmt terms lo' up')

-- | Kernel INCONSISTENT, the only code C's mass-point stage (not yet
-- ported, M3) can add. Such rejections are not excused: none has been
-- observed, and excusing them would mask stage-2 bugs.
kernelInconsistent :: Int
kernelInconsistent = toRcode (Kernel TclInconsistent)

runPCase :: PCase -> IO (Either String [String])
runPCase pc = do
  let Right s = structureOf (pcFrame pc)
      Right ix = buildIndex s
      Right ps0 = newPState s ix
      tots = [atTot (altTree s a) | a <- [1 .. nAlts s]]
      nt = totVars ix
      arr xs = (U.listArray (0, nt) (0 : map fst xs), U.listArray (0, nt) (0 : map snd xs))
  c0 <- either cNewFlat (\alts -> cNewTree [(n, [(xType x, xNext x, xDown x) | x <- xs]) | (n, xs) <- alts]) (pcFrame pc)
  cL <- cLoad
  if c0 /= 0 || cL /= 0
    then pure (Left ("setup failed: " ++ show (c0, cL)))
    else go s ix tots arr ps0 (pcOps pc) []
  where
    go s ix tots _ ps [] ls = compareHull s ix tots ps ls
    go s ix tots arr ps (op : ops) ls = do
      (cRc, (hRc, ps'), name) <- case op of
        OBox xs -> do
          c <- cSetPBox tots (map fst xs) (map snd xs)
          let (r, ps1) = setPBox s ix (arr xs) ps
          pure (c, (rcOf r, ps1), "box")
        OMbox xs -> do
          c <- cSetPMbox tots (map fst xs) (map snd xs)
          let (r, ps1) = setPMbox s ix (arr xs) ps
          pure (c, (rcOf r, ps1), "mbox")
        OStmt terms lo up -> do
          c <- cAddPStmt terms lo up
          let (r, ps1) = addPStatement s ix (PStmt terms lo up) ps
          pure (c, (either toRcode id r, ps1), "stmt")
      let tag = name ++ " " ++ show (if cRc > 0 then 0 else cRc)
      if cRc == hRc
        then go s ix tots arr ps' ops (tag : ls)
        else
          pure . Left $
            name ++ " rc: C " ++ show cRc ++ ", hs " ++ show hRc ++ " after " ++ show (reverse ls)
              ++ (if cRc == kernelInconsistent && hRc >= 0
                    then " (C may have rejected in load_P stage 3, mass point: not yet ported, M3)"
                    else "")

    compareHull s ix tots ps ls = do
      results <- forM [False, True] $ \global -> do
        (c, lo, _, up) <- cGetPHull global tots
        pure $ case pstHull ps of
          Nothing
            | c == toRcode (Kernel TclDetached) -> Nothing
            | otherwise -> Just ("hull rc on detached frame: C " ++ show c)
          Just h
            | c /= 0 -> Just ("hull rc: C " ++ show c ++ ", hs 0")
            | otherwise ->
                let hs = [hullAt ix h global a t | a <- [1 .. nAlts s], t <- [1 .. atTot (altTree s a)]]
                    bad = [ (f, (l, u), hv)
                          | (f, l, u, hv) <- zip4' [1 :: Int ..] lo up hs, (l, u) /= hv ]
                in if null bad
                     then Nothing
                     else Just ((if global then "global" else "local") ++ " hull mismatch (B1, C, hs): " ++ show (take 4 bad))
      pure $ case [e | Just e <- results] of
        [] -> Right (reverse ls)
        (e : _) -> Left e
    zip4' (a : as) (b : bs) (c : cs) (d : ds) = (a, b, c, d) : zip4' as bs cs ds
    zip4' _ _ _ _ = []
