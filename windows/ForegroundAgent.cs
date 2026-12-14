using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

// Use executable paths and window metadata only, never titles or contents.
public static class TokcatForegroundAgent {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint process);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr process, uint flags, StringBuilder path, ref uint length);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("user32.dll")] static extern bool SystemParametersInfo(uint action, uint parameter, out bool value, uint flags);
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    delegate bool WindowVisitor(IntPtr window, IntPtr context);
    [DllImport("user32.dll")] static extern bool EnumWindows(WindowVisitor visitor, IntPtr context);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr window, uint command);
    [DllImport("user32.dll", EntryPoint="GetWindowLongW")] static extern uint GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect bounds);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr window, uint attribute, out uint value, uint size);
    const uint WS_VISIBLE=0x10000000, WS_POPUP=0x80000000, WS_CHILD=0x40000000, WS_DISABLED=0x08000000;
    const uint WS_EX_TOOLWINDOW=0x80, WS_EX_NOACTIVATE=0x08000000;
    const int GWL_STYLE=-16, GWL_EXSTYLE=-20;
    const uint GW_OWNER=4, DWMWA_CLOAKED=14;

    public static string SourceForExecutable(string path) {
        if (string.IsNullOrEmpty(path)) return null;
        string name=Path.GetFileName(path).ToLowerInvariant();
        switch(name) {
            case "codex.exe": return "Codex";
            // Current Store builds of Codex ship their GUI as ChatGPT.exe.
            case "chatgpt.exe": return path.IndexOf(@"\OpenAI.Codex_",StringComparison.OrdinalIgnoreCase)>=0 ? "Codex" : null;
            case "claude.exe": return "Claude Code";
            case "workbuddy.exe": return "WorkBuddy";
            case "workbuddyai.exe": case "workbuddy-ai.exe": case "workbuddy ai.exe": return "WorkBuddy AI";
            case "deepseek harness.exe": case "dsh desktop.exe": return "DeepSeek Harness";
            default: return null;
        }
    }
    public static string CurrentSource() {
        uint process; if(GetWindowThreadProcessId(GetForegroundWindow(),out process)==0) return null;
        return ProcessSource(process);
    }
    static string ProcessSource(uint process) {
        IntPtr handle=OpenProcess(0x1000,false,process); if(handle==IntPtr.Zero) return null;
        try { uint length=32768; var path=new StringBuilder((int)length); return QueryFullProcessImageName(handle,0,path,ref length) ? SourceForExecutable(path.ToString()) : null; }
        finally { CloseHandle(handle); }
    }
    public static bool IsConversationWindow(uint style, uint exStyle, bool owned, int width, int height) {
        return !owned && width>=320 && height>=200 && (style & WS_VISIBLE)!=0 &&
            (style & (WS_POPUP|WS_CHILD|WS_DISABLED))==0 && (exStyle & (WS_EX_TOOLWINDOW|WS_EX_NOACTIVATE))==0;
    }
    public sealed class CodexFocus {
        public readonly long VisibleWindow, SingleWindow;
        public CodexFocus(long visible, bool hasOtherWindows) {
            VisibleWindow = visible;
            SingleWindow = hasOtherWindows ? 0 : visible;
        }
    }

    public static CodexFocus CurrentCodexFocus() {
        IntPtr front=GetForegroundWindow();
        uint process, cloaked;
        Rect rect;
        if (front==IntPtr.Zero || GetWindowThreadProcessId(front,out process)==0 || ProcessSource(process)!="Codex" ||
            !IsWindowVisible(front) || IsIconic(front) || MonitorFromWindow(front,0)==IntPtr.Zero ||
            DwmGetWindowAttribute(front,DWMWA_CLOAKED,out cloaked,4)!=0 || cloaked!=0 ||
            !GetWindowRect(front,out rect) || !IsConversationWindow(GetWindowLong(front,GWL_STYLE),
                GetWindowLong(front,GWL_EXSTYLE),GetWindow(front,GW_OWNER)!=IntPtr.Zero,
                rect.Right-rect.Left,rect.Bottom-rect.Top)) return null;

        // The saved route spans windows. A second visible window makes the
        // route ambiguous. A hidden conversation allows receipt-backed flashes only.
        bool found=false, hidden=false;
        bool unique=EnumWindows(delegate(IntPtr window, IntPtr context) {
            if (window==front) { found=true; return true; }
            uint owner;
            if (GetWindowThreadProcessId(window,out owner)==0 || owner!=process) return true;
            if (IsIconic(window)) { hidden=true; return true; }
            if (IsWindowVisible(window)) {
                uint otherCloaked;
                if (DwmGetWindowAttribute(window,DWMWA_CLOAKED,out otherCloaked,4)!=0 || otherCloaked==0) return false;
                hidden=true;
                return true;
            }
            // Ignore thin or non-activating Electron helpers.
            Rect other;
            if (!GetWindowRect(window,out other)) return false;
            if (other.Right-other.Left>=320 && other.Bottom-other.Top>=200 &&
                (GetWindowLong(window,GWL_EXSTYLE) & (WS_EX_TOOLWINDOW|WS_EX_NOACTIVATE))==0) hidden=true;
            return true;
        },IntPtr.Zero);
        uint current;
        if (!unique || !found || GetForegroundWindow()!=front || GetWindowThreadProcessId(front,out current)==0 ||
            current!=process || !IsWindowVisible(front) || IsIconic(front)) return null;
        return new CodexFocus(front.ToInt64(), hidden);
    }
    public static bool AnimationsEnabled { get { bool enabled; return !SystemParametersInfo(0x1042,0,out enabled,0) || enabled; } }
}
