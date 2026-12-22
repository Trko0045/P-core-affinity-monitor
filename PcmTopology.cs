using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class PcmTopology
{
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetLogicalProcessorInformationEx(
        int relationship, IntPtr buffer, ref uint returnedLength);

    public ulong AllMask;       // every logical processor (group 0)
    public ulong PMask;         // highest efficiency class
    public ulong PNoHtMask;     // one thread per P-core
    public ulong LpeMask;       // low-power cores (no L3 cache)
    public int PCores;
    public int ECores;
    public int LpeCores;
    public bool Hybrid;
    public int Groups = 1;

    public static PcmTopology Detect()
    {
        const int RelationAll = 0xFFFF;
        uint length = 0;
        GetLogicalProcessorInformationEx(RelationAll, IntPtr.Zero, ref length);
        if (length == 0)
            throw new Exception("Unable to get CPU topology size.");

        IntPtr buffer = Marshal.AllocHGlobal((int)length);
        try
        {
            if (!GetLogicalProcessorInformationEx(RelationAll, buffer, ref length))
                throw new Exception("CPU topology query failed. Windows error: " +
                                    Marshal.GetLastWin32Error());
            byte[] data = new byte[length];
            Marshal.Copy(buffer, data, 0, (int)length);
            return Parse(data);
        }
        finally { Marshal.FreeHGlobal(buffer); }
    }

    public static PcmTopology Parse(byte[] data)
    {
        PcmTopology t = new PcmTopology();
        List<KeyValuePair<byte, ulong>> cores = new List<KeyValuePair<byte, ulong>>();
        ulong l3 = 0;
        int offset = 0;

        while (offset + 8 <= data.Length)
        {
            int relation = BitConverter.ToInt32(data, offset);
            int size = BitConverter.ToInt32(data, offset + 4);
            if (size < 8 || size > data.Length - offset)
                throw new Exception("Invalid CPU topology data.");

            if (relation == 0 && size >= 48)          // processor core
            {
                byte cls = data[offset + 9];
                int count = BitConverter.ToUInt16(data, offset + 30);
                for (int i = 0; i < count && 32 + (i + 1) * 16 <= size; i++)
                {
                    int g = offset + 32 + i * 16;
                    int group = BitConverter.ToUInt16(data, g + 8);
                    if (group + 1 > t.Groups) t.Groups = group + 1;
                    if (group == 0)
                        cores.Add(new KeyValuePair<byte, ulong>(cls, BitConverter.ToUInt64(data, g)));
                }
            }
            else if (relation == 2 && size >= 56 && data[offset + 8] == 3)   // L3 cache
            {
                int count = Math.Max(1, (int)BitConverter.ToUInt16(data, offset + 38));
                for (int i = 0; i < count && 40 + (i + 1) * 16 <= size; i++)
                {
                    int g = offset + 40 + i * 16;
                    if (BitConverter.ToUInt16(data, g + 8) == 0)
                        l3 |= BitConverter.ToUInt64(data, g);
                }
            }
            offset += size;
        }

        if (cores.Count == 0)
            throw new Exception("No CPU cores found in topology data.");

        byte high = 0, low = 255;
        foreach (KeyValuePair<byte, ulong> c in cores)
        {
            if (c.Key > high) high = c.Key;
            if (c.Key < low) low = c.Key;
        }
        t.Hybrid = high != low;

        foreach (KeyValuePair<byte, ulong> c in cores)
        {
            t.AllMask |= c.Value;
            if (c.Key == high)
            {
                t.PCores++;
                t.PMask |= c.Value;
                t.PNoHtMask |= c.Value & (~c.Value + 1);   // lowest set bit
            }
            else if (l3 != 0 && (c.Value & l3) == 0)
            {
                t.LpeCores++;
                t.LpeMask |= c.Value;
            }
            else t.ECores++;
        }
        return t;
    }
}
