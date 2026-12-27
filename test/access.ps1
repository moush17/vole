# A screen reader for the tests, with UI Automation of .NET, and by COM for what .NET does not know. test/access_windows_test.exs starts it, and it does what the test says. By itself it does nothing.
#   powershell -ExecutionPolicy Bypass -File access.ps1 <port of the test on 127.0.0.1> <seconds until it ends in any case>
# It also ends when the connection does, so it never outlives the test. A message is a list of texts, each with its size in 4 bytes, and the size of all in 4 bytes before it.
# The first text of an answer is "ok" or "error". What Windows tells by itself comes between the answers with "event" there.
# A press or a change of a value goes by COM only. .NET gives the node the focus before it, and cannot leave that out. A press by COM can also ask for the focus, and that brings the window to the front. So run it only on a desktop of its own, see the test.
param([int]$Port, [int]$Seconds)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
$code = @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Automation.Text;

public static class Reader {
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr c);
    static NetworkStream line;
    static readonly object writing = new object();

    // ---- The connection

    static byte[] Take(int n) {
        var b = new byte[n];
        for (int at = 0; at < n;) {
            int got = line.Read(b, at, n - at);
            if (got <= 0) throw new EndOfStreamException();
            at += got;
        }
        return b;
    }
    static int Number(byte[] b, int at) { return b[at] << 24 | b[at + 1] << 16 | b[at + 2] << 8 | b[at + 3]; }
    static byte[] Bytes(int n) { return new byte[] { (byte)(n >> 24), (byte)(n >> 16), (byte)(n >> 8), (byte)n }; }
    static List<string> Hear() {
        var b = Take(Number(Take(4), 0));
        var all = new List<string>();
        for (int at = 0; at < b.Length;) {
            int n = Number(b, at);
            all.Add(Encoding.UTF8.GetString(b, at + 4, n));
            at += 4 + n;
        }
        return all;
    }
    static void Say(IEnumerable<string> all) {
        var o = new MemoryStream();
        foreach (var s in all) {
            var b = Encoding.UTF8.GetBytes(s);
            o.Write(Bytes(b.Length), 0, 4);
            o.Write(b, 0, b.Length);
        }
        var body = o.ToArray();
        lock (writing) {
            line.Write(Bytes(body.Length), 0, 4);
            line.Write(body, 0, body.Length);
        }
    }

    public static void Run(int port, int seconds) {
        SetProcessDpiAwarenessContext(new IntPtr(-4)); // real pixels
        new Timer(delegate { Environment.Exit(3); }, null, seconds * 1000, -1);
        line = new TcpClient("127.0.0.1", port).GetStream();
        // UI Automation wants no thread with windows.
        var thread = new Thread(Loop);
        thread.SetApartmentState(ApartmentState.MTA);
        thread.Start();
        thread.Join();
    }
    static void Loop() {
        try {
            for (;;) {
                var q = Hear();
                var answer = new List<string> { "ok" };
                try {
                    Do(q[0], q.GetRange(1, q.Count - 1), answer);
                } catch (Exception e) {
                    answer = new List<string> { "error", e.GetType().Name, "0x" + Marshal.GetHRForException(e).ToString("X8"), e.ToString() };
                }
                Say(answer);
            }
        } catch (IOException) {
        }
        Environment.Exit(0);
    }

    // ---- What the test can ask

    static string Text(object o) {
        if (o is double) return ((double)o).ToString("R", CultureInfo.InvariantCulture);
        if (o is System.Windows.Rect) { var r = (System.Windows.Rect)o; return r.IsEmpty ? "" : Text(r.X) + " " + Text(r.Y) + " " + Text(r.Width) + " " + Text(r.Height); }
        return Convert.ToString(o, CultureInfo.InvariantCulture);
    }
    static string Id(AutomationElement e) { return string.Join(".", Array.ConvertAll(e.GetRuntimeId(), delegate(int n) { return n.ToString(); })); }
    static IntPtr Own(string handle) { return new IntPtr(long.Parse(handle)); }
    static AutomationElement Window(string handle) { return AutomationElement.FromHandle(Own(handle)); }

    // What the test holds: elements and ranges. An answer has the place in this list, and "" for none.
    static readonly List<object> held = new List<object>();
    static string Hold(object o) {
        if (o == null) return "";
        held.Add(o);
        return (held.Count - 1).ToString();
    }
    // The nodes that `find` holds, as COM knows them.
    static readonly Dictionary<string, Element> raw = new Dictionary<string, Element>();
    static AutomationElement Node(string at) { return (AutomationElement)held[int.Parse(at)]; }
    static TextPatternRange Range(string at) { return (TextPatternRange)held[int.Parse(at)]; }
    static T Pattern<T>(string at, AutomationPattern p) { return (T)Node(at).GetCurrentPattern(p); }
    static TextPattern Words(string at) { return Pattern<TextPattern>(at, TextPattern.Pattern); }
    static E Enum<E>(string s) { return (E)System.Enum.Parse(typeof(E), s); }
    static double Real(string s) { return double.Parse(s, CultureInfo.InvariantCulture); }
    static System.Windows.Point Point(List<string> a, int at) { return new System.Windows.Point(Real(a[at]), Real(a[at + 1])); }
    static AutomationElement Find(string window, string name) { return Window(window).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.NameProperty, name)); }

    static void Do(string what, List<string> a, List<string> answer) {
        switch (what) {
        case "tree": Tree(Window(a[0]), 0, answer); break;
        case "window": answer.Add(Hold(Window(a[0]))); break;
        case "find":
            var found = Hold(Find(a[0], a[1]));
            answer.Add(found);
            try {
                var node = Com().ElementFromHandle(Own(a[0])).FindFirst(4, com.CreatePropertyCondition(30005, a[1]));
                if (found != "" && node != null) raw[found] = node;
            } catch (COMException) { } // it went in between
            break;
        case "at": answer.Add(Hold(AutomationElement.FromPoint(Point(a, 0)))); break;
        case "node": Node(answer, Node(a[0])); break;
        case "go": answer.Add(Hold(Go(Node(a[0]), a[1]))); break;
        case "same": answer.Add(Text(held[int.Parse(a[0])].Equals(held[int.Parse(a[1])]))); break;
        case "container": answer.Add(Hold(Pattern<SelectionItemPattern>(a[0], SelectionItemPattern.Pattern).Current.SelectionContainer)); break;
        case "selected":
            var list = Pattern<SelectionPattern>(a[0], SelectionPattern.Pattern).Current;
            answer.Add(Text(list.CanSelectMultiple));
            foreach (var e in list.GetSelection()) answer.Add(e.Current.Name);
            break;
        case "press": case "toggle": case "expand": case "collapse": case "select": case "add": case "remove": case "show": case "number": case "value": case "half": case "mark": case "mark more": case "scroll to":
            int code = Press(raw[a[0]], what, a.Count > 1 ? a[1] : "");
            if (code < 0) throw new COMException(what, code);
            break;
        // Ranges of a text
        case "document": answer.Add(Hold(Words(a[0]).DocumentRange)); break;
        case "visible": foreach (var r in Words(a[0]).GetVisibleRanges()) answer.Add(Hold(r)); break;
        case "selection": foreach (var r in Words(a[0]).GetSelection()) answer.Add(Hold(r)); break;
        case "from": answer.Add(Hold(Words(a[0]).RangeFromPoint(Point(a, 1)))); break;
        case "text": answer.Add(Range(a[0]).GetText(int.Parse(a[1]))); break;
        case "clone": answer.Add(Hold(Range(a[0]).Clone())); break;
        case "expand to": Range(a[0]).ExpandToEnclosingUnit(Enum<TextUnit>(a[1])); break;
        case "move": answer.Add(Text(Range(a[0]).Move(Enum<TextUnit>(a[1]), int.Parse(a[2])))); break;
        case "end": answer.Add(Text(Range(a[0]).MoveEndpointByUnit(Enum<TextPatternRangeEndpoint>(a[1]), Enum<TextUnit>(a[2]), int.Parse(a[3])))); break;
        case "end to": Range(a[0]).MoveEndpointByRange(Enum<TextPatternRangeEndpoint>(a[1]), Range(a[2]), Enum<TextPatternRangeEndpoint>(a[3])); break;
        case "compare": answer.Add(Text(Range(a[0]).Compare(Range(a[1])))); break;
        case "compare ends": answer.Add(Text(Range(a[0]).CompareEndpoints(Enum<TextPatternRangeEndpoint>(a[1]), Range(a[2]), Enum<TextPatternRangeEndpoint>(a[3])))); break;
        case "find text": answer.Add(Hold(Range(a[0]).FindText(a[1], a[2] == "back", a[3] == "any case"))); break;
        case "read only": answer.Add(Text(Range(a[0]).GetAttributeValue(TextPattern.IsReadOnlyAttribute))); break;
        case "bold": answer.Add(Text(Range(a[0]).GetAttributeValue(TextPattern.FontWeightAttribute) == AutomationElement.NotSupported)); break;
        case "boxes": foreach (var r in Range(a[0]).GetBoundingRectangles()) answer.Add(Text(r)); break;
        case "element": answer.Add(Hold(Range(a[0]).GetEnclosingElement())); answer.Add(Text(Range(a[0]).GetChildren().Length)); break;
        // The whole text in steps of a unit, as a reader goes through it.
        case "units":
            var all = Words(a[0]).DocumentRange;
            var one = all.Clone();
            var unit = Enum<TextUnit>(a[1]);
            one.ExpandToEnclosingUnit(unit);
            do answer.Add(one.GetText(-1)); while (one.Move(unit, 1) == 1);
            break;
        case "time":
            var watch = System.Diagnostics.Stopwatch.StartNew();
            for (int i = int.Parse(a[0]); i > 0; i--) Do(a[1], a.GetRange(2, a.Count - 2), new List<string>());
            answer.Add(Text(watch.Elapsed.TotalMilliseconds / int.Parse(a[0])));
            break;
        case "listen": Listen(Window(a[0])); break;
        case "listen more": ListenMore(Own(a[0])); break;
        case "deaf": Automation.RemoveAllEventHandlers(); if (com != null) com.RemoveAllEventHandlers(); break;
        case "property": answer.Add(Text(Com().ElementFromHandle(Own(a[0])).GetCurrentPropertyValue(int.Parse(a[1])))); break;
        case "forget": held.Clear(); raw.Clear(); GC.Collect(); GC.WaitForPendingFinalizers(); GC.Collect(); GC.WaitForPendingFinalizers(); break;
        default: throw new ArgumentException(what);
        }
    }
    static AutomationElement Go(AutomationElement e, string way) {
        var w = TreeWalker.RawViewWalker;
        switch (way) {
        case "parent": return w.GetParent(e);
        case "next": return w.GetNextSibling(e);
        case "before": return w.GetPreviousSibling(e);
        case "first": return w.GetFirstChild(e);
        default: return w.GetLastChild(e);
        }
    }

    // ---- What Windows tells by itself

    static void Tell(string what, object sender, params string[] more) {
        try {
            string name;
            try { name = ((AutomationElement)sender).Current.Name; } catch (Exception) { name = "gone"; } // also when its program ends in this moment
            var all = new List<string> { "event", what, name };
            all.AddRange(more);
            Say(all);
        } catch (IOException) {
        }
    }
    static void Listen(AutomationElement window) {
        var own = Id(window);
        // This one hears all programs.
        Automation.AddAutomationFocusChangedEventHandler(delegate(object o, AutomationFocusChangedEventArgs e) {
            try { if ((Id((AutomationElement)o) + ".").StartsWith(own + ".")) Tell("focus", o); } catch (Exception) { }
        });
        Automation.AddStructureChangedEventHandler(window, TreeScope.Subtree, delegate(object o, StructureChangedEventArgs e) { Tell("children", o, e.StructureChangeType.ToString()); });
        Automation.AddAutomationPropertyChangedEventHandler(window, TreeScope.Subtree, delegate(object o, AutomationPropertyChangedEventArgs e) {
            Tell(e.Property.ProgrammaticName.Split('.')[1].Replace("Property", ""), o, Text(e.OldValue), Text(e.NewValue));
        }, AutomationElement.NameProperty, AutomationElement.HelpTextProperty, AutomationElement.IsEnabledProperty, AutomationElement.BoundingRectangleProperty, TogglePattern.ToggleStateProperty,
            SelectionItemPattern.IsSelectedProperty, ExpandCollapsePattern.ExpandCollapseStateProperty, RangeValuePattern.ValueProperty, ValuePattern.ValueProperty);
        foreach (var id in new[] { TextPattern.TextChangedEvent, TextPattern.TextSelectionChangedEvent, SelectionItemPattern.ElementSelectedEvent, SelectionItemPattern.ElementAddedToSelectionEvent, SelectionItemPattern.ElementRemovedFromSelectionEvent })
            Automation.AddAutomationEventHandler(id, window, TreeScope.Subtree, delegate(object o, AutomationEventArgs e) { Tell(e.EventId.ProgrammaticName.Split('.')[1].Replace("Event", ""), o); });
    }

    static Automation5 com;
    static Automation5 Com() {
        if (com == null) {
            com = (Automation5)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("e22ad333-b25f-460c-83d0-0581107395c9")));
            // By the docs, a press sets no focus then. Windows still asks for it.
            com.SetAutoSetFocus(0);
        }
        return com;
    }
    static object Way(Element e, int id) {
        var way = e.GetCurrentPattern(id);
        if (way == null) throw new InvalidOperationException("Unsupported Pattern");
        return way;
    }
    // All that can set the focus of a node. The answer is the error of this call. That of .NET can be the one of a call before it.
    static int Press(Element e, string what, string value) {
        switch (what) {
        case "press": return ((Invoker)Way(e, 10000)).Invoke();
        case "toggle": return ((Toggler)Way(e, 10015)).Toggle();
        case "expand": return ((Fold)Way(e, 10005)).Expand();
        case "collapse": return ((Fold)Way(e, 10005)).Collapse();
        case "select": return ((Choice)Way(e, 10010)).Select();
        case "add": return ((Choice)Way(e, 10010)).AddToSelection();
        case "remove": return ((Choice)Way(e, 10010)).RemoveFromSelection();
        case "show": return ((Scroll)Way(e, 10017)).ScrollIntoView();
        case "number": return ((Place)Way(e, 10003)).SetValue(Real(value));
        case "value": return ((Field)Way(e, 10002)).SetValue(value);
        case "half": return ((Field)Way(e, 10002)).SetValue("a\uD83D"); // half a character has no form in UTF-8
        }
        // The first place of these words, and without words the word at the selection.
        var text = (TextWay)Way(e, 10014);
        var part = value == "" ? text.GetSelection().GetElement(0) : text.DocumentRange().FindText(value, 0, 0);
        if (value == "") part.ExpandToEnclosingUnit(2); // TextUnit_Word
        return what == "mark" ? part.Select() : what == "mark more" ? part.AddToSelection() : part.ScrollIntoView(1);
    }
    static void ListenMore(IntPtr window) {
        var e = Com().ElementFromHandle(window);
        com.AddAutomationEventHandler(20024, e, 7, IntPtr.Zero, new Live()); // UIA_LiveRegionChangedEventId, the node with all below it
        com.AddNotificationEventHandler(e, 7, IntPtr.Zero, new Said());
    }
    class Live : EventHandler5 {
        public void Handle(Element e, int id) { Say(new[] { "event", "live", e.GetCurrentPropertyValue(30005) as string }); }
    }
    class Said : NotificationHandler {
        public void Handle(Element e, int kind, int how, string words, string activity) { Say(new[] { "event", "say", words, kind.ToString(), how.ToString(), activity }); }
    }

    // Each node with all below it: how deep it is, its id, control type, name, help and rectangle, and its states.
    static void Tree(AutomationElement e, int deep, List<string> answer) {
        answer.Add(deep.ToString());
        Node(answer, e);
        for (var c = TreeWalker.RawViewWalker.GetFirstChild(e); c != null; c = TreeWalker.RawViewWalker.GetNextSibling(c)) Tree(c, deep + 1, answer);
    }
    static void Node(List<string> answer, AutomationElement e) {
        var i = e.Current;
        answer.Add(Id(e));
        answer.Add(i.ControlType.ProgrammaticName.Replace("ControlType.", ""));
        answer.Add(i.Name);
        answer.Add(i.HelpText);
        answer.Add(Text(i.BoundingRectangle));
        answer.Add(States(e));
    }
    static string States(AutomationElement e) {
        var all = new List<string>();
        var i = e.Current;
        if (!i.IsEnabled) all.Add("disabled");
        if (i.IsOffscreen) all.Add("offscreen");
        if (i.IsKeyboardFocusable) all.Add("focusable");
        if (i.HasKeyboardFocus) all.Add("focused");
        foreach (var p in e.GetSupportedPatterns()) {
            object x = e.GetCurrentPattern(p);
            if (x is TogglePattern) all.Add("toggle=" + ((TogglePattern)x).Current.ToggleState);
            else if (x is SelectionItemPattern) all.Add("selected=" + ((SelectionItemPattern)x).Current.IsSelected);
            else if (x is ExpandCollapsePattern) all.Add("open=" + ((ExpandCollapsePattern)x).Current.ExpandCollapseState);
            else if (x is RangeValuePattern) { var v = ((RangeValuePattern)x).Current; all.Add("range=" + Text(v.Value) + "/" + Text(v.Minimum) + "/" + Text(v.Maximum) + "/" + v.IsReadOnly); }
            else if (x is ValuePattern) all.Add("value=" + ((ValuePattern)x).Current.Value + "/" + ((ValuePattern)x).Current.IsReadOnly);
            else all.Add(p.ProgrammaticName.Replace("PatternIdentifiers.Pattern", ""));
        }
        all.Sort(string.CompareOrdinal);
        return string.Join(" ", all);
    }
}

// The parts of uiautomationclient.h that are used here. GAP(n) stands for n methods that nobody calls.
[ComImport, Guid("25f700c8-d816-4057-a9dc-3cbdee77e256"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Automation5 {
    GAP(3) Element ElementFromHandle(IntPtr window);
    GAP(16) IntPtr CreatePropertyCondition(int id, [MarshalAs(UnmanagedType.Struct)] object value);
    GAP(8) void AddAutomationEventHandler(int id, Element e, int scope, IntPtr cache, EventHandler5 handler);
    GAP(8) void RemoveAllEventHandlers();
    GAP(17) void SetAutoSetFocus(int on);
    GAP(8) void AddNotificationEventHandler(Element e, int scope, IntPtr cache, NotificationHandler handler);
}
[ComImport, Guid("d22108aa-8ac5-49a5-837b-37bbb3d7591e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Element {
    GAP(2) Element FindFirst(int scope, IntPtr condition);
    GAP(4) [return: MarshalAs(UnmanagedType.Struct)] object GetCurrentPropertyValue(int id);
    GAP(5) [return: MarshalAs(UnmanagedType.IUnknown)] object GetCurrentPattern(int id);
}
[ComImport, Guid("fb377fbe-8ea6-46d5-9c73-6499642d3059"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Invoker { [PreserveSig] int Invoke(); }
[ComImport, Guid("94cf8058-9b8d-4ab9-8bfd-4cd0a33c8c70"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Toggler { [PreserveSig] int Toggle(); }
[ComImport, Guid("619be086-1f4e-4ee4-bafa-210128738730"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Fold { [PreserveSig] int Expand(); [PreserveSig] int Collapse(); }
[ComImport, Guid("a8efa66a-0fda-421a-9194-38021f3578ea"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Choice { [PreserveSig] int Select(); [PreserveSig] int AddToSelection(); [PreserveSig] int RemoveFromSelection(); }
[ComImport, Guid("b488300f-d015-4f19-9c29-bb595e3645ef"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Scroll { [PreserveSig] int ScrollIntoView(); }
[ComImport, Guid("59213f4f-7346-49e5-b120-80555987a148"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Place { [PreserveSig] int SetValue(double v); }
[ComImport, Guid("a94cd8b1-0844-4cd6-9d2d-640537ab39e9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Field { [PreserveSig] int SetValue([MarshalAs(UnmanagedType.BStr)] string v); }
[ComImport, Guid("32eba289-3583-42c9-9c59-3b6d9a1e9b6a"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface TextWay { GAP(2) Ranges GetSelection(); GAP(1) Part DocumentRange(); }
[ComImport, Guid("ce4ae76a-e717-4c98-81ea-47371d028eb6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Ranges { GAP(1) Part GetElement(int at); }
[ComImport, Guid("a543cc6a-f4ae-494b-8239-c814481187a8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface Part { GAP(3) void ExpandToEnclosingUnit(int unit); GAP(1) Part FindText([MarshalAs(UnmanagedType.BStr)] string words, int back, int anyCase); GAP(7) [PreserveSig] int Select(); [PreserveSig] int AddToSelection(); GAP(1) [PreserveSig] int ScrollIntoView(int top); }
[ComImport, ComVisible(true), Guid("146c3c17-f12e-4e22-8c27-f894b9b79c69"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface EventHandler5 { void Handle(Element e, int id); }
[ComImport, ComVisible(true), Guid("c7cb2637-e6c2-4d0c-85de-4948c02175c7"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)] public interface NotificationHandler {
    void Handle(Element e, int kind, int how, [MarshalAs(UnmanagedType.BStr)] string words, [MarshalAs(UnmanagedType.BStr)] string activity);
}
'@
$script:n = 0
$code = [regex]::Replace($code, 'GAP\((\d+)\)', { param($m) -join (1..[int]$m.Groups[1].Value | ForEach-Object { "void m$(($script:n++))();" }) })
Add-Type -ReferencedAssemblies UIAutomationClient, UIAutomationTypes, WindowsBase -TypeDefinition $code
[Reader]::Run($Port, $Seconds)
