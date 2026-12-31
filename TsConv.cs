using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public class HvnConv {
  [DllImport("kernel32", SetLastError=true, CharSet=CharSet.Unicode)]
  static extern IntPtr LoadLibraryExW(string path, IntPtr h, uint flags);
  [DllImport("kernel32")]
  static extern IntPtr VirtualAlloc(IntPtr addr, UIntPtr size, uint type, uint prot);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate void CtorDel(IntPtr self);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate int SeedDel(IntPtr self, ulong a1, ulong a2);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate int IntDel(IntPtr self, int a);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate int InitDel(IntPtr self, IntPtr pathStr, IntPtr saltStr);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate int EncDel(IntPtr self, IntPtr src, uint n, uint offLo, uint offHi, IntPtr dst, IntPtr outLen);

  static int bi;
  static CtorDel pctor;
  static SeedDel pseed;
  static IntDel pnext8;
  static InitDel initFn;
  static EncDel encFn;

  static IntPtr Alloc(int size) {
    IntPtr p = VirtualAlloc(IntPtr.Zero, (UIntPtr)size, 0x3000, 0x40);
    for (int i = 0; i < size; i++) Marshal.WriteByte(p, i, 0);
    return p;
  }
  static IntPtr MakeLongString(string s) {
    IntPtr st = Alloc(24);
    IntPtr buf = Alloc(s.Length + 1);
    byte[] b = Encoding.UTF8.GetBytes(s);
    Marshal.Copy(b, 0, buf, b.Length);
    Marshal.WriteInt32(st, 0, buf.ToInt32());
    Marshal.WriteInt32(st, 16, s.Length);
    Marshal.WriteInt32(st, 20, s.Length);
    return st;
  }
  static IntPtr MakeSsoString(byte[] b) {
    IntPtr st = Alloc(24);
    Marshal.Copy(b, 0, st, b.Length);
    Marshal.WriteInt32(st, 16, b.Length);
    Marshal.WriteInt32(st, 20, 15);
    return st;
  }
  static uint Crc32(byte[] data) {
    uint[] t = new uint[256];
    for (uint i = 0; i < 256; i++) {
      uint c = i;
      for (int k = 0; k < 8; k++) c = ((c & 1) != 0) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
      t[i] = c;
    }
    uint crc = 0xFFFFFFFFu;
    for (int i = 0; i < data.Length; i++) crc = t[(crc ^ data[i]) & 0xFF] ^ (crc >> 8);
    return crc ^ 0xFFFFFFFFu;
  }
  static byte[] ReadAllShared(string f) {
    using (FileStream fs = new FileStream(f, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
      byte[] b = new byte[fs.Length];
      int off = 0;
      while (off < b.Length) { int r = fs.Read(b, off, b.Length - off); if (r <= 0) break; off += r; }
      return b;
    }
  }

  public static string Init(string dll) {
    bi = LoadLibraryExW(dll, IntPtr.Zero, 8).ToInt32();
    if (bi == 0) return "LoadLibrary failed " + Marshal.GetLastWin32Error();
    pctor = (CtorDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x7A300)), typeof(CtorDel));
    pseed = (SeedDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x7A3F0)), typeof(SeedDel));
    pnext8 = (IntDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x7A590)), typeof(IntDel));
    initFn = (InitDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x83A30)), typeof(InitDel));
    encFn = (EncDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x85800)), typeof(EncDel));
    return "";
  }

  [DllImport("kernel32")]
  static extern bool VirtualFree(IntPtr addr, UIntPtr size, uint type);
  static void Free(IntPtr p) { if (p != IntPtr.Zero) { try { VirtualFree(p, UIntPtr.Zero, 0x8000); } catch { } } }

  public static string DecryptToStream(string f, Stream outs) {
    IntPtr r = IntPtr.Zero, st1 = IntPtr.Zero, st2 = IntPtr.Zero, angel = IntPtr.Zero;
    IntPtr src32 = IntPtr.Zero, dst32 = IntPtr.Zero, outLen = IntPtr.Zero, src = IntPtr.Zero, dst = IntPtr.Zero;
    try {
      byte[] whole = ReadAllShared(f);
      if (whole.Length < 18 || BitConverter.ToUInt32(whole, 0) != 0x004E5648u) return "not-hvn";
      ulong T = BitConverter.ToUInt64(whole, 6);
      uint ck = BitConverter.ToUInt32(whole, 14);
      string d1 = Path.GetDirectoryName(f);
      string d0 = Path.GetDirectoryName(d1);
      string dir = d1.EndsWith(".hls", StringComparison.OrdinalIgnoreCase) ? d1 : (d0 != null && d0.EndsWith(".hls", StringComparison.OrdinalIgnoreCase) ? d0 : d1);
      r = Alloc(0x40); pctor(r); pseed(r, T, T);
      byte[] salt = new byte[10];
      for (int i = 0; i < 9; i++) salt[i] = (byte)((pnext8(r, 0) & 0xFF) % 0x5E + 33);
      salt[9] = 0;
      angel = Alloc(0x1000);
      Marshal.WriteIntPtr(angel, new IntPtr(unchecked(bi + 0x52b214)));
      st1 = MakeLongString(dir); st2 = MakeSsoString(salt);
      int ir = initFn(angel, st1, st2);
      if (ir != 0) return "init-" + ir;
      byte[] constb = new byte[32];
      byte[] ctmp = Encoding.ASCII.GetBytes("abcaksdfhsadyfigifuhiten1231sdk");
      Array.Copy(ctmp, constb, ctmp.Length);
      src32 = Alloc(64); Marshal.Copy(constb, 0, src32, 32);
      dst32 = Alloc(128); outLen = Alloc(8);
      Marshal.WriteInt32(outLen, 0, 32);
      encFn(angel, src32, 32, 0, 0, dst32, outLen);
      byte[] encb = new byte[32]; Marshal.Copy(dst32, encb, 0, 32);
      if (Crc32(encb) != ck) return "crc-mismatch";
      int n = whole.Length - 18;
      src = Alloc(n); Marshal.Copy(whole, 18, src, n);
      dst = Alloc(n + 64);
      Marshal.WriteInt32(outLen, 0, n);
      encFn(angel, src, (uint)n, 0, 0, dst, outLen);
      byte[] d = new byte[n]; Marshal.Copy(dst, d, 0, n);
      outs.Write(d, 0, n);
      return "OK";
    } finally {
      Free(dst); Free(src); Free(outLen); Free(dst32); Free(src32); Free(angel); Free(st2); Free(st1); Free(r);
    }
  }
}