using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;

public static class DisplayConfig
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Adapter { public uint Low; public int High; }

    [StructLayout(LayoutKind.Sequential)]
    public struct Source { public Adapter adapter; public uint id, mode, status; }

    [StructLayout(LayoutKind.Sequential)]
    public struct Target
    {
        public Adapter adapter;
        public uint id, mode, technology, rotation, scaling, refreshNumerator, refreshDenominator, scan, available, status;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct Path { public Source source; public Target target; public uint flags; }

    [StructLayout(LayoutKind.Explicit, Size = 64)]
    public struct Mode
    {
        [FieldOffset(0)] public uint type;
        [FieldOffset(4)] public uint id;
        [FieldOffset(8)] public Adapter adapter;
        [FieldOffset(16)] public uint width;
        [FieldOffset(20)] public uint height;
        [FieldOffset(24)] public uint format;
        [FieldOffset(28)] public int x;
        [FieldOffset(32)] public int y;
        // Retain the entire native union when reading a target timing for rollback.
        [FieldOffset(40)] private ulong timingTail1;
        [FieldOffset(48)] private ulong timingTail2;
        [FieldOffset(56)] private ulong timingTail3;
        [FieldOffset(36)] private uint timingMiddle;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Header { public uint type, size; public Adapter adapter; public uint id; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct TargetName
    {
        public Header header;
        public uint flags, technology;
        public ushort manufacturer, product;
        public uint connector;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string devicePath;
    }

    [StructLayout(LayoutKind.Explicit, Size = 80)]
    private struct PreferredMode
    {
        [FieldOffset(0)] public Header header;
        [FieldOffset(20)] public uint width;
        [FieldOffset(24)] public uint height;
    }

    public sealed class Snapshot
    {
        public Path[] Paths;
        public Mode[] Modes;
    }

    public sealed class Screen
    {
        public string Id, Name;
        public bool Active, Available, Primary;
        public int X, Y, Width, Height;
        internal List<Path> Paths = new List<Path>();
    }

    [DllImport("user32.dll")]
    private static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
    [DllImport("user32.dll")]
    private static extern int QueryDisplayConfig(uint flags, ref uint paths, [Out] Path[] pathData,
        ref uint modes, [Out] Mode[] modeData, IntPtr topology);
    [DllImport("user32.dll")]
    private static extern int SetDisplayConfig(uint paths, Path[] pathData, uint modes, Mode[] modeData, uint flags);
    [DllImport("user32.dll")]
    private static extern int DisplayConfigGetDeviceInfo(ref TargetName request);
    [DllImport("user32.dll")]
    private static extern int DisplayConfigGetDeviceInfo(ref PreferredMode request);

    private const uint Active = 1, Invalid = uint.MaxValue, Supplied = 0x20;
    private const uint Validate = 0x40, Apply = 0x80, Save = 0x200;

    private static void Check(int code, string action)
    {
        if (code != 0) throw new InvalidOperationException(action + " failed (Windows error " + code + ").");
    }

    public static Snapshot Read(bool activeOnly)
    {
        uint flags = activeOnly ? 2u : 1u;
        for (int attempt = 0; attempt < 4; attempt++)
        {
            uint paths, modes;
            Check(GetDisplayConfigBufferSizes(flags, out paths, out modes), "Reading display counts");
            var pathData = new Path[paths];
            var modeData = new Mode[modes];
            int result = QueryDisplayConfig(flags, ref paths, pathData, ref modes, modeData, IntPtr.Zero);
            if (result == 122) continue;
            Check(result, "Reading display configuration");
            Array.Resize(ref pathData, (int)paths);
            Array.Resize(ref modeData, (int)modes);
            return new Snapshot { Paths = pathData, Modes = modeData };
        }
        throw new InvalidOperationException("Display connections are changing. Refresh and try again.");
    }

    private static string Key(Adapter adapter, uint id)
    {
        return adapter.High + ":" + adapter.Low + ":" + id;
    }

    public static Screen[] GetScreens(Snapshot snapshot)
    {
        var screens = new Dictionary<string, Screen>();
        foreach (Path path in snapshot.Paths)
        {
            bool active = (path.flags & Active) != 0;
            if (!active && path.target.available == 0) continue;
            string key = Key(path.target.adapter, path.target.id);
            Screen screen;
            if (!screens.TryGetValue(key, out screen))
            {
                var name = new TargetName { header = new Header { type = 2, size = (uint)Marshal.SizeOf(typeof(TargetName)),
                    adapter = path.target.adapter, id = path.target.id } };
                if (DisplayConfigGetDeviceInfo(ref name) != 0 || String.IsNullOrEmpty(name.devicePath)) continue;
                screen = new Screen { Id = name.devicePath, Name = name.name };
                var preferred = new PreferredMode { header = new Header { type = 3, size = 80,
                    adapter = path.target.adapter, id = path.target.id } };
                if (DisplayConfigGetDeviceInfo(ref preferred) == 0)
                {
                    bool portrait = path.target.rotation == 2 || path.target.rotation == 4;
                    screen.Width = (int)(portrait ? preferred.height : preferred.width);
                    screen.Height = (int)(portrait ? preferred.width : preferred.height);
                }
                screens.Add(key, screen);
            }
            screen.Paths.Add(path);
            screen.Available |= path.target.available != 0;
            screen.Active |= active;
            if (active && path.source.mode < snapshot.Modes.Length)
            {
                Mode mode = snapshot.Modes[path.source.mode];
                screen.Width = (int)mode.width;
                screen.Height = (int)mode.height;
                screen.X = mode.x;
                screen.Y = mode.y;
                screen.Primary = mode.x == 0 && mode.y == 0;
            }
        }
        return screens.Values.ToArray();
    }

    private static bool Assign(Screen[] screens, int index, Path[] paths, HashSet<string> used)
    {
        if (index == screens.Length) return true;
        foreach (Path path in screens[index].Paths)
        {
            string key = Key(path.source.adapter, path.source.id);
            if (!used.Add(key)) continue;
            paths[index] = path;
            if (Assign(screens, index + 1, paths, used)) return true;
            used.Remove(key);
        }
        return false;
    }

    public static Snapshot Plan(Screen[] screens, int[] coordinates)
    {
        if (screens.Length == 0 || coordinates.Length != screens.Length * 2)
            throw new ArgumentException("Select at least one display.");
        var paths = new Path[screens.Length];
        if (!Assign(screens, 0, paths, new HashSet<string>()))
            throw new InvalidOperationException("Windows could not allocate a separate desktop to each selected display.");
        var modes = new Mode[paths.Length];
        for (int i = 0; i < paths.Length; i++)
        {
            if (screens[i].Width <= 0 || screens[i].Height <= 0)
                throw new InvalidOperationException("Windows did not report a usable resolution for " + screens[i].Name + ".");
            paths[i].flags = Active;
            paths[i].source.mode = (uint)i;
            paths[i].target.mode = Invalid;
            if (paths[i].target.rotation == 0) paths[i].target.rotation = 1;
            if (paths[i].target.scaling == 0) paths[i].target.scaling = 128;
            paths[i].target.refreshNumerator = paths[i].target.refreshDenominator = paths[i].target.scan = 0;
            modes[i] = new Mode { type = 1, id = paths[i].source.id, adapter = paths[i].source.adapter,
                width = (uint)screens[i].Width, height = (uint)screens[i].Height, format = 4,
                x = coordinates[i * 2], y = coordinates[i * 2 + 1] };
        }
        return new Snapshot { Paths = paths, Modes = modes };
    }

    public static void ValidatePlan(Snapshot plan) { Set(plan, Validate); }
    public static void Activate(Snapshot plan) { Set(plan, Apply); }
    public static void Keep(Snapshot plan) { Set(plan, Apply | Save); }

    private static void Set(Snapshot plan, uint flags)
    {
        Check(SetDisplayConfig((uint)plan.Paths.Length, plan.Paths, (uint)plan.Modes.Length, plan.Modes,
            Supplied | flags), "Setting the display layout");
    }
}
