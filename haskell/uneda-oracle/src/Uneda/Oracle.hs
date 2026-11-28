-- | The C reference build (build/libuneda.a) as an oracle.
--
-- Everything acts on one PS frame (user frame 1, criterion 1) at a time, as
-- the C API itself only has one loaded frame. Not thread-safe; call 'cInit'
-- once, and 'cCleanup' after each test case. Return values are the raw C
-- return codes.
module Uneda.Oracle
  ( cInit
  , cCleanup
  , cNewFlat
  , cNewTree
  , cLoad
  , cRealIndex
  , cTotIndex
  , cSetPBox
  , cSetPMbox
  , cAddPStmt
  , cGetPHull
  ) where

import Foreign
import Foreign.C.String (castCharToCChar)
import Foreign.C.Types

foreign import ccall "orc_init" c_init :: IO CInt
foreign import ccall "orc_cleanup" c_cleanup :: IO ()
foreign import ccall "orc_new_flat" c_new_flat :: CInt -> Ptr CInt -> IO CInt
foreign import ccall "orc_new_tree" c_new_tree
  :: CInt -> Ptr CInt -> Ptr CInt -> Ptr CChar -> Ptr CInt -> Ptr CInt -> IO CInt
foreign import ccall "orc_load" c_load :: IO CInt
foreign import ccall "orc_real_index" c_real_index :: CInt -> CInt -> IO CInt
foreign import ccall "orc_tot_index" c_tot_index :: CInt -> CInt -> IO CInt
foreign import ccall "orc_set_P_box" c_set_P_box
  :: CInt -> Ptr CInt -> Ptr CDouble -> Ptr CDouble -> IO CInt
foreign import ccall "orc_set_P_mbox" c_set_P_mbox
  :: CInt -> Ptr CInt -> Ptr CDouble -> Ptr CDouble -> IO CInt
foreign import ccall "orc_add_P_stmt" c_add_P_stmt
  :: CInt -> Ptr CInt -> Ptr CInt -> Ptr CInt -> CDouble -> CDouble -> IO CInt
foreign import ccall "orc_get_P_hull" c_get_P_hull
  :: CInt -> CInt -> Ptr CInt -> Ptr CDouble -> Ptr CDouble -> Ptr CDouble -> IO CInt

ints :: [Int] -> (Ptr CInt -> IO a) -> IO a
ints xs = withArray (map fromIntegral xs ++ [0])

dbls :: [Double] -> (Ptr CDouble -> IO a) -> IO a
dbls xs = withArray (map realToFrac xs ++ [0])

rc :: IO CInt -> IO Int
rc = fmap fromIntegral

-- | @DTL_init@, then disable FP traps (see cbits/oracle.c).
cInit :: IO Int
cInit = rc c_init

-- | Unload and dispose the frame, if any.
cCleanup :: IO ()
cCleanup = c_cleanup

-- | @DTL_new_PS_flat_frame@ with the given consequence counts.
cNewFlat :: [Int] -> IO Int
cNewFlat cs = ints cs $ \p -> rc (c_new_flat (fromIntegral (length cs)) p)

-- | @DTL_new_PS_tree_frame@: per alternative the declared node count and
-- nodes @1..@ as (type, next, down).
cNewTree :: [(Int, [(Char, Int, Int)])] -> IO Int
cNewTree alts =
  ints (map fst alts) $ \pn ->
    ints (scanl (+) 0 (map (length . snd) alts)) $ \po ->
      withArray (map (\(t, _, _) -> castCharToCChar t) nodes ++ [0]) $ \pt ->
        ints (map (\(_, x, _) -> x) nodes) $ \px ->
          ints (map (\(_, _, d) -> d) nodes) $ \pd ->
            rc (c_new_tree (fromIntegral (length alts)) pn po pt px pd)
  where nodes = concatMap snd alts

-- | @DTL_load_frame@.
cLoad :: IO Int
cLoad = rc c_load

-- | @TCL_get_real_index@ on the loaded frame.
cRealIndex :: Int -> Int -> IO Int
cRealIndex a c = rc (c_real_index (fromIntegral a) (fromIntegral c))

-- | @TCL_get_tot_index@ on the loaded frame.
cTotIndex :: Int -> Int -> IO Int
cTotIndex a c = rc (c_tot_index (fromIntegral a) (fromIntegral c))

-- | @DTL_set_P_box@; node counts per alternative, then lo/up in B1 order.
cSetPBox :: [Int] -> [Double] -> [Double] -> IO Int
cSetPBox tot lo up =
  ints tot $ \pt -> dbls lo $ \pl -> dbls up $ \pu ->
    rc (c_set_P_box (fromIntegral (length tot)) pt pl pu)

-- | @DTL_set_P_mbox@; as 'cSetPBox'.
cSetPMbox :: [Int] -> [Double] -> [Double] -> IO Int
cSetPMbox tot lo up =
  ints tot $ \pt -> dbls lo $ \pl -> dbls up $ \pu ->
    rc (c_set_P_mbox (fromIntegral (length tot)) pt pl pu)

-- | @DTL_add_P_statement@ with terms (alt, node, sign).
cAddPStmt :: [(Int, Int, Int)] -> Double -> Double -> IO Int
cAddPStmt terms lo up =
  ints [a | (a, _, _) <- terms] $ \pa ->
    ints [c | (_, c, _) <- terms] $ \pc ->
      ints [s | (_, _, s) <- terms] $ \ps ->
        rc (c_add_P_stmt (fromIntegral (length terms)) pa pc ps (realToFrac lo) (realToFrac up))

-- | @DTL_get_P_hull@: return code and (lo, mid, up) in B1 order.
cGetPHull :: Bool -> [Int] -> IO (Int, [Double], [Double], [Double])
cGetPHull global tot = do
  let n = sum tot
  ints tot $ \pt ->
    allocaArray (n + 1) $ \pl -> allocaArray (n + 1) $ \pm -> allocaArray (n + 1) $ \pu -> do
      r <- rc (c_get_P_hull (if global then 1 else 0) (fromIntegral (length tot)) pt pl pm pu)
      let get p = map realToFrac <$> peekArray n p
      (,,,) r <$> get pl <*> get pm <*> get pu
