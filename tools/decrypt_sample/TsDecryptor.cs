using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Collections.Generic;

public class TsDecryptor {
  [DllImport("kernel32", SetLastError=true, CharSet=CharSet.Unicode)]
  public static extern IntPtr LoadLibraryExW(string path, IntPtr h, uint flags);
  [DllImport("kernel32")]
  public static extern IntPtr VirtualAlloc(IntPtr addr, UIntPtr size, uint type, uint prot);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate void CtorDel(IntPtr self);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate int SeedDel(IntPtr self, ulong a1, ulong a2);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate int IntDel(IntPtr self, int a);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate int InitDel(IntPtr self, IntPtr pathStr, IntPtr saltStr);
  [UnmanagedFunctionPointer(CallingConvention.ThisCall)] delegate int EncDel(IntPtr self, IntPtr src, uint n, uint offLo, uint offHi, IntPtr dst, IntPtr outLen);

  static IntPtr Alloc(int size) {
    IntPtr p = VirtualAlloc(IntPtr.Zero, (UIntPtr)size, 0x3000, 0x40);
    for (int i = 0; i < size; i++) Marshal.WriteByte(p, i, 0);
    return p;
  }
  static IntPtr MakeLongString(string s) {
    IntPtr st = Alloc(24);
    IntPtr buf = Alloc(s.Length + 1);
    byte[] b = Encoding.ASCII.GetBytes(s);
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

  public static string Run(string dll, string root, string outDir) {
    StringBuilder sb = new StringBuilder();
    int bi = LoadLibraryExW(dll, IntPtr.Zero, 8).ToInt32();
    if (bi == 0) return "LoadLibrary failed: " + Marshal.GetLastWin32Error();
    CtorDel pctor = (CtorDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x7A300)), typeof(CtorDel));
    SeedDel pseed = (SeedDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x7A3F0)), typeof(SeedDel));
    IntDel pnext8 = (IntDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x7A590)), typeof(IntDel));
    InitDel init = (InitDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x83A30)), typeof(InitDel));
    EncDel enc = (EncDel)Marshal.GetDelegateForFunctionPointer(new IntPtr(unchecked(bi + 0x85800)), typeof(EncDel));
    if (!Directory.Exists(outDir)) Directory.CreateDirectory(outDir);
    string[] files = Directory.GetFiles(root, "0.ts", SearchOption.AllDirectories);
    Array.Sort(files);
    byte[] constb = new byte[32];
    byte[] ctmp = Encoding.ASCII.GetBytes("abcaksdfhsadyfigifuhiten1231sdk");
    Array.Copy(ctmp, constb, ctmp.Length);
    int okCount = 0;
    foreach (string f in files) {
      try {
        byte[] whole = ReadAllShared(f);
        if (whole.Length < 18 || BitConverter.ToUInt32(whole, 0) != 0x004E5648u) { sb.AppendLine("SKIP(no HVN header) " + f); continue; }
        ushort ver = BitConverter.ToUInt16(whole, 4);
        ulong T = BitConverter.ToUInt64(whole, 6);
        uint ck = BitConverter.ToUInt32(whole, 14);
        string dir = Path.GetDirectoryName(Path.GetDirectoryName(f));
        IntPtr r = Alloc(0x40); pctor(r); pseed(r, T, T);
        byte[] salt = new byte[10];
        for (int i = 0; i < 9; i++) salt[i] = (byte)((pnext8(r, 0) & 0xFF) % 0x5E + 33);
        salt[9] = 0;
        IntPtr angel = Alloc(0x1000);
        Marshal.WriteIntPtr(angel, new IntPtr(unchecked(bi + 0x52b214)));
        int ir = init(angel, MakeLongString(dir), MakeSsoString(salt));
        if (ir != 0) { sb.AppendLine("FAIL init=" + ir + " " + Path.GetFileName(dir)); continue; }
        IntPtr src32 = Alloc(64); Marshal.Copy(constb, 0, src32, 32);
        IntPtr dst32 = Alloc(128); IntPtr outLen = Alloc(8);
        Marshal.WriteInt32(outLen, 0, 32);
        enc(angel, src32, 32, 0, 0, dst32, outLen);
        byte[] encb = new byte[32]; Marshal.Copy(dst32, encb, 0, 32);
        bool ckOk = (Crc32(encb) == ck);
        int n = whole.Length - 18;
        IntPtr src = Alloc(n); Marshal.Copy(whole, 18, src, n);
        IntPtr dst = Alloc(n + 64);
        Marshal.WriteInt32(outLen, 0, n);
        enc(angel, src, (uint)n, 0, 0, dst, outLen);
        byte[] d = new byte[n]; Marshal.Copy(dst, d, 0, n);
        bool isTs = d.Length > 0 && d[0] == 0x47;
        string baseName = Path.GetFileName(dir);
        string ext = isTs ? ".ts" : ".mp4";
        string outf = Path.Combine(outDir, baseName + "_0" + ext);
        File.WriteAllBytes(outf, d);
        int sync = 0, pkts = 0;
        if (isTs) { for (int i = 0; i + 188 <= n; i += 188) { pkts++; if (d[i] == 0x47) sync++; } }
        string kind = isTs ? ("TS sync " + sync + "/" + pkts) : ("MP4 tag=" + Encoding.ASCII.GetString(d, 4, Math.Min(8, n - 4)));
        sb.AppendLine((ckOk ? "OK  " : "CKFAIL ") + baseName + " ver=" + ver + " T=" + T + " bytes=" + n + " crc=" + (ckOk ? "match" : "MISMATCH") + " " + kind);
        if (ckOk) okCount++;
      } catch (Exception e) { sb.AppendLine("ERR " + f + " " + e.Message); }
    }
    sb.AppendLine("done: " + okCount + "/" + files.Length + " checksum-verified");
    return sb.ToString();
  }
}
