using System;
using System.IO;
using System.Runtime.InteropServices;

// Windows Common Item Dialog in folder mode. No paths are saved by this component.
internal sealed class WindowsFolderPicker : IDisposable
{
    private const uint FileSystemOptions = 0x20 | 0x40; // FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM
    private const uint NoChangeDir = 0x8;
    private const uint DontAddToRecent = 0x02000000;
    private const uint FileSystemPath = 0x80058000; // SIGDN_FILESYSPATH
    private const int UserCancelled = unchecked((int)0x800704C7);
    private IFileDialog dialog;

    internal WindowsFolderPicker(string initialPath, string title)
    {
        dialog = (IFileDialog)new FileOpenDialog();
        try
        {
            dialog.SetOptions(Options | FileSystemOptions | NoChangeDir | DontAddToRecent);
            dialog.SetTitle(title);
            if (!Directory.Exists(initialPath)) initialPath = Path.GetDirectoryName(initialPath);
            if (Directory.Exists(initialPath))
            {
                Guid iid = typeof(IShellItem).GUID;
                IShellItem item;
                SHCreateItemFromParsingName(initialPath, IntPtr.Zero, ref iid, out item);
                try { dialog.SetFolder(item); }
                finally { Marshal.ReleaseComObject(item); }
            }
        }
        catch { Dispose(); throw; }
    }

    internal uint Options
    {
        get { uint options; dialog.GetOptions(out options); return options; }
    }

    internal string Select(IntPtr owner)
    {
        int result = dialog.Show(owner);
        if (result == UserCancelled) return null;
        Marshal.ThrowExceptionForHR(result);
        IShellItem selected;
        dialog.GetResult(out selected);
        try
        {
            string path;
            selected.GetDisplayName(FileSystemPath, out path);
            return path;
        }
        finally { Marshal.ReleaseComObject(selected); }
    }

    public void Dispose()
    {
        if (dialog == null) return;
        Marshal.ReleaseComObject(dialog);
        dialog = null;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, PreserveSig = false)]
    private static extern void SHCreateItemFromParsingName(string path, IntPtr context, ref Guid iid, out IShellItem item);

    [ComImport, Guid("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7")]
    private class FileOpenDialog { }

    // Preserve the vtable order from shobjidl_core.h through the last method used.
    [ComImport, Guid("42F85136-DB7E-439C-85F1-E4075D135FC8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IFileDialog
    {
        [PreserveSig] int Show(IntPtr owner);
        void SetFileTypes(uint count, IntPtr types);
        void SetFileTypeIndex(uint index);
        void GetFileTypeIndex(out uint index);
        void Advise(IntPtr events, out uint cookie);
        void Unadvise(uint cookie);
        void SetOptions(uint options);
        void GetOptions(out uint options);
        void SetDefaultFolder(IShellItem item);
        void SetFolder(IShellItem item);
        void GetFolder(out IShellItem item);
        void GetCurrentSelection(out IShellItem item);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string name);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string name);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string title);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string text);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetResult(out IShellItem item);
    }

    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem
    {
        void BindToHandler(IntPtr context, ref Guid handler, ref Guid iid, out IntPtr value);
        void GetParent(out IShellItem parent);
        void GetDisplayName(uint format, [MarshalAs(UnmanagedType.LPWStr)] out string path);
    }
}
