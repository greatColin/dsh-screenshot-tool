# Native region picker for the Windows Host half.
#
# One borderless, always-on-top window is placed on every display and shows that
# display's frozen capture at its physical size, so the selection happens on the
# real screen - the way a desktop chat app's screenshot tool behaves - instead of
# inside the Harness page.
#
# Two phases per display:
#   1. select  - drag a region (Enter / double-click / Done accepts, Esc / right
#                click / Cancel discards).
#   2. annotate - the region stays, a tool row appears: rectangle, ellipse,
#                arrow, text (with a pixel-size row), numbered marker, undo,
#                reselect. Annotations are drawn inside the region; Ctrl+Z
#                removes the last one. Done renders them into the crop.
#
# Contract with the Host half:
#   -Config <json>  { output, result, labels: { hint, hintAnnotate, cancel,
#                     confirm, rect, ellipse, arrow, text, marker, undo,
#                     reselect } }
#   -Demo <ms>      test hook: accept a centered region after ms, no user input
#   -CompileOnly    compile the C# and exit (fast syntax check)
# Prints one line: __DSH_PICK__<result json>
#
# The C# source stays ASCII: localized labels arrive through the JSON config, so
# the script survives any console code page when loaded with -File.
param(
  [string]$Config = '',
  [int]$Demo = 0,
  [switch]$CompileOnly,
  [string]$Pin = '',
  [int]$PinX = -2147483648,
  [int]$PinY = -2147483648,
  [string]$PinHint = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

$signature = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

public static class DshScreenPicker
{
    // Localized labels, assigned by the PowerShell wrapper before Run().
    public static string Hint = "Drag to select a region";
    public static string HintAnnotate = "Pick a tool, then drag inside the region; Ctrl+Z undoes";
    public static string CancelText = "Cancel";
    public static string ConfirmText = "Done";
    public static string RectText = "Rect";
    public static string EllipseText = "Ellipse";
    public static string ArrowText = "Arrow";
    public static string TextText = "Text";
    public static string MarkerText = "Number";
    public static string UndoText = "Undo";
    public static string ReselectText = "Reselect";
    public static string PinText = "Pin";
    public static string CopyText = "Copy";
    public static string SendText = "Send";
    public static string PinHint = "Drag to move - scroll to zoom - right click to close";

    const string UIFamily = "Microsoft YaHei UI";
    static readonly Color Brand = Color.FromArgb(77, 107, 254);
    static readonly Color BrandHover = Color.FromArgb(66, 96, 250);
    static readonly Color Ink = Color.FromArgb(255, 69, 58);
    static readonly int[] TextSizes = new int[] { 14, 18, 22, 28, 36 };

    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] public struct MONITORINFOEX
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
    }
    public delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdc, IntPtr rect, IntPtr data);

    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc proc, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFOEX info);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT point);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("shcore.dll")] static extern int SetProcessDpiAwareness(int value);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);

    public enum ToolKind { None, Rect, Ellipse, Arrow, Text, Marker }

    public sealed class Display
    {
        public int Index;
        public int X;
        public int Y;
        public int Width;
        public int Height;
        public bool Primary;
        public bool Cursor;
        public Bitmap Image;
    }

    /** One drawn mark. Positions are relative to the region's top-left corner. */
    public sealed class Annotation
    {
        public ToolKind Kind;
        public Rectangle Bounds;   // rect / ellipse
        public Point Start;        // arrow tail
        public Point End;          // arrow head
        public Point Position;     // text top-left, or marker centre
        public string Text;
        public float FontSize;     // pixels
        public int Number;         // marker
    }

    public static string Run(string outputPath, string resultPath, int demoMs)
    {
        try
        {
            MakeDpiAware();
            Display[] displays = CaptureAll();
            if (displays.Length == 0) return Failure("no display is available");

            Session session = new Session(outputPath, resultPath);
            int focus = 0;
            for (int i = 0; i < displays.Length; i++) if (displays[i].Cursor) focus = i;

            List<OverlayForm> forms = new List<OverlayForm>();
            for (int i = 0; i < displays.Length; i++)
            {
                OverlayForm form = new OverlayForm(displays[i], session);
                form.SilentShow = i != focus;
                forms.Add(form);
            }
            session.Forms = forms;
            if (demoMs > 0) forms[focus].ScheduleDemo(demoMs);
            for (int i = 0; i < forms.Count; i++) if (i != focus) forms[i].Show();

            if (!session.Done) Application.Run(forms[focus]);
            for (int i = 0; i < forms.Count; i++)
            {
                try { forms[i].ReleaseImage(); } catch { }
            }
            return session.Done && session.Result != null ? session.Result : "{\"cancelled\":true}";
        }
        catch (Exception error)
        {
            return Failure(error.Message);
        }
    }

    static void MakeDpiAware()
    {
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-3))) return; } catch { }
        try { if (SetProcessDpiAwareness(2) == 0) return; } catch { }
        try { SetProcessDPIAware(); } catch { }
    }

    static Display[] CaptureAll()
    {
        List<Display> list = new List<Display>();
        MonitorEnumProc proc = delegate(IntPtr monitor, IntPtr hdc, IntPtr rect, IntPtr data)
        {
            MONITORINFOEX info = new MONITORINFOEX();
            info.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
            if (GetMonitorInfo(monitor, ref info))
            {
                Display display = new Display();
                display.X = info.rcMonitor.Left;
                display.Y = info.rcMonitor.Top;
                display.Width = info.rcMonitor.Right - info.rcMonitor.Left;
                display.Height = info.rcMonitor.Bottom - info.rcMonitor.Top;
                display.Primary = (info.dwFlags & 1) == 1;
                list.Add(display);
            }
            return true;
        };
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, proc, IntPtr.Zero);
        if (list.Count == 0) return new Display[0];

        list.Sort(delegate(Display a, Display b)
        {
            int byX = a.X.CompareTo(b.X);
            return byX != 0 ? byX : a.Y.CompareTo(b.Y);
        });

        POINT cursor;
        bool hasCursor = GetCursorPos(out cursor);
        for (int i = 0; i < list.Count; i++)
        {
            Display display = list[i];
            display.Index = i;
            if (hasCursor &&
                cursor.X >= display.X && cursor.X < display.X + display.Width &&
                cursor.Y >= display.Y && cursor.Y < display.Y + display.Height) display.Cursor = true;

            Bitmap bitmap = new Bitmap(display.Width, display.Height);
            using (Graphics graphics = Graphics.FromImage(bitmap))
            {
                graphics.CopyFromScreen(display.X, display.Y, 0, 0, bitmap.Size, CopyPixelOperation.SourceCopy);
            }
            display.Image = bitmap;
        }
        bool anyCursor = false;
        for (int i = 0; i < list.Count; i++) if (list[i].Cursor) anyCursor = true;
        if (!anyCursor) list[0].Cursor = true;
        return list.ToArray();
    }

    public static string Failure(string message)
    {
        return "{\"error\":" + Quote(message) + "}";
    }

    public static string Quote(string text)
    {
        if (text == null) return "null";
        StringBuilder builder = new StringBuilder(text.Length + 8);
        builder.Append('"');
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (c == '"' || c == '\\') builder.Append('\\').Append(c);
            else if (c == '\n') builder.Append("\\n");
            else if (c == '\r') builder.Append("\\r");
            else if (c == '\t') builder.Append("\\t");
            else if (c < ' ') builder.Append(' ');
            else builder.Append(c);
        }
        builder.Append('"');
        return builder.ToString();
    }

    public sealed class Session
    {
        readonly string outputPath;
        readonly string resultPath;
        public List<OverlayForm> Forms = new List<OverlayForm>();
        public bool Done;
        public string Result;

        public Session(string output, string result)
        {
            outputPath = output;
            resultPath = result;
        }

        public void Cancel()
        {
            if (Done) return;
            Done = true;
            Result = "{\"cancelled\":true}";
            Persist();
            CloseAll();
        }

        public void Confirm(OverlayForm form, string action)
        {
            if (Done) return;
            form.FlushEditor();
            Rectangle source = form.SourceRegion();
            if (source.Width < 1 || source.Height < 1) return;
            if (action != "pin" && action != "copy") action = "send";
            string pinFile = "";
            try
            {
                using (Bitmap crop = form.Snapshot.Clone(source, PixelFormat.Format32bppArgb))
                {
                    form.Compose(crop, source);
                    if (action == "copy")
                    {
                        try
                        {
                            // copy: true flushes the pixels so they outlive this process.
                            using (Bitmap copy = new Bitmap(crop))
                            {
                                Clipboard.SetDataObject(copy, true);
                            }
                        }
                        catch
                        {
                            // A busy clipboard must not lose the crop: hand it back instead.
                            action = "send";
                            crop.Save(outputPath, ImageFormat.Png);
                        }
                    }
                    else if (action == "pin")
                    {
                        pinFile = Path.Combine(Path.GetTempPath(),
                            "dsh-screenshot-pin-" + Guid.NewGuid().ToString("N") + ".png");
                        crop.Save(pinFile, ImageFormat.Png);
                    }
                    else
                    {
                        crop.Save(outputPath, ImageFormat.Png);
                    }
                }
            }
            catch (Exception error)
            {
                Done = true;
                Result = Failure(error.Message);
                Persist();
                CloseAll();
                return;
            }
            Done = true;
            StringBuilder text = new StringBuilder(240);
            text.Append("{\"cancelled\":false");
            text.Append(",\"action\":").Append(Quote(action));
            text.Append(",\"file\":").Append(Quote(action == "pin" ? pinFile : outputPath));
            text.Append(",\"width\":").Append(source.Width);
            text.Append(",\"height\":").Append(source.Height);
            text.Append(",\"display\":").Append(form.DisplayIndex);
            text.Append(",\"x\":").Append(source.X);
            text.Append(",\"y\":").Append(source.Y);
            text.Append(",\"annotations\":").Append(form.AnnotationCount);
            if (action == "pin")
            {
                Point origin = form.PinOrigin();
                text.Append(",\"pin\":").Append(Quote(pinFile));
                text.Append(",\"pinX\":").Append(origin.X);
                text.Append(",\"pinY\":").Append(origin.Y);
            }
            text.Append('}');
            Result = text.ToString();
            Persist();
            CloseAll();
        }

        void Persist()
        {
            try { File.WriteAllText(resultPath, Result, new UTF8Encoding(false)); } catch { }
        }

        void CloseAll()
        {
            for (int i = 0; i < Forms.Count; i++)
            {
                try { Forms[i].Hide(); Forms[i].Close(); } catch { }
            }
            Application.Exit();
        }
    }

    sealed class HitButton
    {
        public string Id;
        public string Label;
        public Rectangle Bounds;
        public bool Primary;
        public bool Active;
        public bool Enabled;
    }

    public sealed class OverlayForm : Form
    {
        public readonly Bitmap Snapshot;
        public readonly int DisplayIndex;
        public bool SilentShow;

        const int MinimumRegion = 4;
        const float StrokeWidth = 3f;
        const float MarkerRadius = 14f;

        readonly Session session;
        readonly Font uiFont = new Font(UIFamily, 9f, FontStyle.Regular, GraphicsUnit.Point);
        readonly List<Annotation> annotations = new List<Annotation>();
        readonly List<HitButton> buttons = new List<HitButton>();

        Rectangle region = Rectangle.Empty;
        Point regionAnchor;
        bool regionDragging;
        Point shapeStart;
        bool shapeDragging;
        Annotation draft;
        ToolKind tool = ToolKind.None;
        int textSize = 18;
        TextBox editor;
        bool closingEditor;
        string hoverId;
        Rectangle barRect = Rectangle.Empty;
        Rectangle sizeBarRect = Rectangle.Empty;
        Rectangle hintRect = Rectangle.Empty;

        public OverlayForm(Display display, Session session)
        {
            Snapshot = display.Image;
            DisplayIndex = display.Index;
            this.session = session;

            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None;
            TopMost = true;
            BackColor = Color.Black;
            DoubleBuffered = true;
            KeyPreview = true;
            Cursor = Cursors.Cross;
            Text = "dsh-screenshot-overlay";
            Bounds = new Rectangle(display.X, display.Y, display.Width, display.Height);
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint, true);
            SetStyle(ControlStyles.StandardDoubleClick, true);
        }

        protected override bool ShowWithoutActivation
        {
            get { return SilentShow; }
        }

        public int AnnotationCount
        {
            get { return annotations.Count; }
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            SetWindowPos(Handle, new IntPtr(-1), Bounds.X, Bounds.Y, Bounds.Width, Bounds.Height, 0x0040);
            Invalidate();
        }

        public void ReleaseImage()
        {
            if (Snapshot != null) Snapshot.Dispose();
            uiFont.Dispose();
        }

        public bool HasRegion
        {
            get { return region.Width >= MinimumRegion && region.Height >= MinimumRegion; }
        }

        public Rectangle SourceRegion()
        {
            if (!HasRegion) return Rectangle.Empty;
            double scaleX = (double)Snapshot.Width / Math.Max(1, ClientSize.Width);
            double scaleY = (double)Snapshot.Height / Math.Max(1, ClientSize.Height);
            int x = (int)Math.Round(region.X * scaleX);
            int y = (int)Math.Round(region.Y * scaleY);
            int width = (int)Math.Round(region.Width * scaleX);
            int height = (int)Math.Round(region.Height * scaleY);
            x = Math.Max(0, Math.Min(Snapshot.Width - 1, x));
            y = Math.Max(0, Math.Min(Snapshot.Height - 1, y));
            width = Math.Max(1, Math.Min(Snapshot.Width - x, width));
            height = Math.Max(1, Math.Min(Snapshot.Height - y, height));
            return new Rectangle(x, y, width, height);
        }

        /** Where the region sits on the desktop, so a pinned copy lands in place. */
        public Point PinOrigin()
        {
            return new Point(Bounds.X + region.X, Bounds.Y + region.Y);
        }

        // ---- annotations -------------------------------------------------

        /** Render the annotations into the crop, scaled from display to source pixels. */
        public void Compose(Bitmap target, Rectangle source)
        {
            if (annotations.Count == 0) return;
            double scale = (double)source.Width / Math.Max(1, region.Width);
            // Text and marker sizes are pixels on the display; match the crop's
            // resolution to this window so a scaled monitor renders them alike.
            float dpi = 96f;
            try
            {
                using (Graphics probe = CreateGraphics()) dpi = probe.DpiX;
                target.SetResolution(dpi, dpi);
            }
            catch
            {
                // Keep the bitmap's own resolution.
            }
            using (Graphics g = Graphics.FromImage(target))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.PixelOffsetMode = PixelOffsetMode.Half;
                g.ScaleTransform((float)scale, (float)scale);
                DrawAnnotations(g, false);
            }
        }

        void DrawAnnotations(Graphics g, bool withDraft)
        {
            for (int i = 0; i < annotations.Count; i++) DrawAnnotation(g, annotations[i]);
            if (withDraft && draft != null) DrawAnnotation(g, draft);
        }

        static void DrawAnnotation(Graphics g, Annotation a)
        {
            if (a.Kind == ToolKind.Rect)
            {
                if (a.Bounds.Width < 2 || a.Bounds.Height < 2) return;
                using (Pen pen = new Pen(Ink, StrokeWidth)) g.DrawRectangle(pen, a.Bounds);
                return;
            }
            if (a.Kind == ToolKind.Ellipse)
            {
                if (a.Bounds.Width < 2 || a.Bounds.Height < 2) return;
                using (Pen pen = new Pen(Ink, StrokeWidth)) g.DrawEllipse(pen, a.Bounds);
                return;
            }
            if (a.Kind == ToolKind.Arrow)
            {
                DrawArrow(g, a.Start, a.End);
                return;
            }
            if (a.Kind == ToolKind.Text)
            {
                if (a.Text == null || a.Text.Length == 0) return;
                using (Font font = new Font(UIFamily, a.FontSize, FontStyle.Regular, GraphicsUnit.Pixel))
                using (SolidBrush shadow = new SolidBrush(Color.FromArgb(96, 0, 0, 0)))
                using (SolidBrush ink = new SolidBrush(Ink))
                {
                    g.DrawString(a.Text, font, shadow, a.Position.X + 1f, a.Position.Y + 1f);
                    g.DrawString(a.Text, font, ink, a.Position.X, a.Position.Y);
                }
                return;
            }
            if (a.Kind == ToolKind.Marker)
            {
                RectangleF circle = new RectangleF(
                    a.Position.X - MarkerRadius, a.Position.Y - MarkerRadius, MarkerRadius * 2f, MarkerRadius * 2f);
                using (SolidBrush fill = new SolidBrush(Ink)) g.FillEllipse(fill, circle);
                using (Font font = new Font(UIFamily, MarkerRadius, FontStyle.Bold, GraphicsUnit.Pixel))
                using (SolidBrush label = new SolidBrush(Color.White))
                using (StringFormat layout = new StringFormat())
                {
                    layout.Alignment = StringAlignment.Center;
                    layout.LineAlignment = StringAlignment.Center;
                    g.DrawString(a.Number.ToString(), font, label, circle, layout);
                }
            }
        }

        static void DrawArrow(Graphics g, Point start, Point end)
        {
            double dx = end.X - start.X;
            double dy = end.Y - start.Y;
            double length = Math.Sqrt(dx * dx + dy * dy);
            if (length < 6) return;
            using (Pen pen = new Pen(Ink, StrokeWidth))
            {
                pen.StartCap = LineCap.Round;
                pen.EndCap = LineCap.Round;
                g.DrawLine(pen, start, end);
            }
            double angle = Math.Atan2(dy, dx);
            float head = 15f;
            PointF left = new PointF(
                (float)(end.X - head * Math.Cos(angle - 0.5)),
                (float)(end.Y - head * Math.Sin(angle - 0.5)));
            PointF right = new PointF(
                (float)(end.X - head * Math.Cos(angle + 0.5)),
                (float)(end.Y - head * Math.Sin(angle + 0.5)));
            using (SolidBrush fill = new SolidBrush(Ink))
            {
                g.FillPolygon(fill, new PointF[] { new PointF(end.X, end.Y), left, right });
            }
        }

        void Undo()
        {
            if (annotations.Count == 0) return;
            annotations.RemoveAt(annotations.Count - 1);
            Invalidate();
        }

        void Reselect()
        {
            CloseEditor(false);
            annotations.Clear();
            draft = null;
            region = Rectangle.Empty;
            tool = ToolKind.None;
            Invalidate();
        }

        public void ClearRegion()
        {
            if (region.IsEmpty) return;
            CloseEditor(false);
            annotations.Clear();
            draft = null;
            region = Rectangle.Empty;
            tool = ToolKind.None;
            Invalidate();
        }

        int NextMarkerNumber()
        {
            int count = 1;
            for (int i = 0; i < annotations.Count; i++)
            {
                if (annotations[i].Kind == ToolKind.Marker) count++;
            }
            return count;
        }

        Point ToLocal(Point point)
        {
            return new Point(point.X - region.X, point.Y - region.Y);
        }

        Point ClampToRegion(Point point)
        {
            return new Point(
                Math.Max(region.X, Math.Min(region.Right - 2, point.X)),
                Math.Max(region.Y, Math.Min(region.Bottom - 2, point.Y)));
        }

        // ---- inline text editor -----------------------------------------

        void OpenEditor(Point point)
        {
            CloseEditor(true);
            TextBox box = new TextBox();
            box.BorderStyle = BorderStyle.FixedSingle;
            box.BackColor = Color.White;
            box.ForeColor = Ink;
            box.Font = new Font(UIFamily, textSize, FontStyle.Regular, GraphicsUnit.Pixel);
            box.Multiline = false;
            int width = Math.Min(360, Math.Max(180, textSize * 12));
            int height = box.Font.Height + 10;
            int left = Math.Max(region.X + 2, Math.Min(point.X, region.Right - width - 2));
            int top = Math.Max(region.Y + 2, Math.Min(point.Y, region.Bottom - height - 2));
            box.Bounds = new Rectangle(left, top, width, height);
            box.KeyDown += EditorKeyDown;
            box.LostFocus += EditorLostFocus;
            editor = box;
            Controls.Add(box);
            box.Focus();
        }

        public void FlushEditor()
        {
            CloseEditor(true);
        }

        void CloseEditor(bool commit)
        {
            if (editor == null || closingEditor) return;
            closingEditor = true;
            TextBox box = editor;
            editor = null;
            try
            {
                Controls.Remove(box);
                if (commit)
                {
                    string value = box.Text == null ? "" : box.Text.Trim();
                    if (value.Length > 0)
                    {
                        Annotation a = new Annotation();
                        a.Kind = ToolKind.Text;
                        a.Text = value;
                        a.FontSize = textSize;
                        a.Position = new Point(box.Left - region.X, box.Top - region.Y);
                        annotations.Add(a);
                    }
                }
                box.Dispose();
            }
            catch
            {
                // The form is closing; the control goes with it.
            }
            closingEditor = false;
            try { Focus(); } catch { }
            Invalidate();
        }

        void EditorKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Escape)
            {
                e.Handled = true;
                e.SuppressKeyPress = true;
                CloseEditor(false);
                return;
            }
            if (e.KeyCode == Keys.Enter)
            {
                e.Handled = true;
                e.SuppressKeyPress = true;
                CloseEditor(true);
            }
        }

        void EditorLostFocus(object sender, EventArgs e)
        {
            if (!closingEditor) CloseEditor(true);
        }

        // ---- toolbar -----------------------------------------------------

        HitButton Button(string id, string label, bool active, bool primary, bool enabled)
        {
            HitButton button = new HitButton();
            button.Id = id;
            button.Label = label;
            button.Active = active;
            button.Primary = primary;
            button.Enabled = enabled;
            int width = TextRenderer.MeasureText(label, uiFont).Width + 22;
            button.Bounds = new Rectangle(0, 0, Math.Max(52, width), 28);
            return button;
        }

        /** Vertical rule separating the tool group from the result group. */
        HitButton Divider()
        {
            HitButton button = new HitButton();
            button.Id = "divider";
            button.Label = "";
            button.Enabled = false;
            button.Bounds = new Rectangle(0, 0, 9, 28);
            return button;
        }

        void LayoutBar()
        {
            buttons.Clear();
            hintRect = Rectangle.Empty;
            bool annotate = HasRegion;
            List<HitButton> items = new List<HitButton>();
            if (annotate)
            {
                items.Add(Button("tool:Rect", RectText, tool == ToolKind.Rect, false, true));
                items.Add(Button("tool:Ellipse", EllipseText, tool == ToolKind.Ellipse, false, true));
                items.Add(Button("tool:Arrow", ArrowText, tool == ToolKind.Arrow, false, true));
                items.Add(Button("tool:Text", TextText, tool == ToolKind.Text, false, true));
                items.Add(Button("tool:Marker", MarkerText, tool == ToolKind.Marker, false, true));
                items.Add(Divider());
                items.Add(Button("undo", UndoText, false, false, annotations.Count > 0));
                items.Add(Button("reselect", ReselectText, false, false, true));
                items.Add(Divider());
                items.Add(Button("pin", PinText, false, false, true));
                items.Add(Button("copy", CopyText, false, false, true));
                items.Add(Button("send", SendText, false, true, true));
            }
            items.Add(Button("cancel", CancelText, false, false, true));

            int padding = 12;
            int gap = 8;
            int content = padding * 2 + gap * (items.Count - 1);
            for (int i = 0; i < items.Count; i++) content += items[i].Bounds.Width;

            string hint = annotate ? HintAnnotate : Hint;
            int hintWidth = 0;
            if (hint != null && hint.Length > 0) hintWidth = TextRenderer.MeasureText(hint, uiFont).Width;
            int available = ClientSize.Width - 32;
            bool showHint = hintWidth > 0 && content + hintWidth + gap * 2 <= available;
            if (showHint) content += hintWidth + gap * 2;

            int barWidth = Math.Min(available, content);
            int left = (ClientSize.Width - barWidth) / 2;
            int top = ClientSize.Height - 44 - 28;
            barRect = new Rectangle(left, top, barWidth, 44);

            int x = barRect.Right - padding;
            for (int i = items.Count - 1; i >= 0; i--)
            {
                HitButton item = items[i];
                x -= item.Bounds.Width;
                item.Bounds = new Rectangle(x, barRect.Y + 8, item.Bounds.Width, 28);
                x -= gap;
                buttons.Add(item);
            }
            if (showHint)
            {
                hintRect = new Rectangle(barRect.X + padding, barRect.Y, Math.Max(0, x - barRect.X - padding), 44);
            }

            sizeBarRect = Rectangle.Empty;
            if (annotate && tool == ToolKind.Text)
            {
                List<HitButton> sizes = new List<HitButton>();
                for (int i = 0; i < TextSizes.Length; i++)
                {
                    int size = TextSizes[i];
                    sizes.Add(Button("size:" + size.ToString(), size.ToString(), textSize == size, false, true));
                }
                int total = padding * 2 + gap * (sizes.Count - 1);
                for (int i = 0; i < sizes.Count; i++) total += sizes[i].Bounds.Width;
                int sizeLeft = (ClientSize.Width - total) / 2;
                sizeBarRect = new Rectangle(sizeLeft, barRect.Y - 38, total, 32);
                int sizeX = sizeBarRect.X + padding;
                for (int i = 0; i < sizes.Count; i++)
                {
                    HitButton item = sizes[i];
                    item.Bounds = new Rectangle(sizeX, sizeBarRect.Y + 2, item.Bounds.Width, 28);
                    sizeX += item.Bounds.Width + gap;
                    buttons.Add(item);
                }
            }
        }

        void DrawBar(Graphics g)
        {
            LayoutBar();
            DrawBarBackground(g, barRect);
            if (!sizeBarRect.IsEmpty) DrawBarBackground(g, sizeBarRect);
            for (int i = 0; i < buttons.Count; i++) DrawButton(g, buttons[i]);
            if (!hintRect.IsEmpty)
            {
                TextRenderer.DrawText(g, HasRegion ? HintAnnotate : Hint, uiFont, hintRect, Color.FromArgb(96, 98, 104),
                    TextFormatFlags.VerticalCenter | TextFormatFlags.Right | TextFormatFlags.NoPadding);
            }
        }

        void DrawBarBackground(Graphics g, Rectangle bounds)
        {
            using (GraphicsPath shadow = Rounded(new Rectangle(bounds.X, bounds.Y + 3, bounds.Width, bounds.Height), 12))
            using (SolidBrush shadowFill = new SolidBrush(Color.FromArgb(46, 0, 0, 0)))
            {
                g.FillPath(shadowFill, shadow);
            }
            using (GraphicsPath path = Rounded(bounds, 12))
            using (SolidBrush fill = new SolidBrush(Color.FromArgb(248, 250, 251, 253)))
            {
                g.FillPath(fill, path);
            }
        }

        void DrawButton(Graphics g, HitButton button)
        {
            if (button.Id == "divider")
            {
                int x = button.Bounds.X + button.Bounds.Width / 2;
                int top = button.Bounds.Y + (button.Bounds.Height - 16) / 2;
                using (Pen rule = new Pen(Color.FromArgb(40, 0, 0, 0), 1f))
                {
                    g.DrawLine(rule, x, top, x, top + 16);
                }
                return;
            }
            Color fill;
            Color label;
            if (!button.Enabled)
            {
                fill = Color.FromArgb(234, 236, 240);
                label = Color.FromArgb(160, 164, 170);
            }
            else if (button.Primary)
            {
                bool hot = hoverId == button.Id;
                fill = hot ? BrandHover : Brand;
                label = Color.White;
            }
            else if (button.Active)
            {
                fill = Brand;
                label = Color.White;
            }
            else if (hoverId == button.Id)
            {
                fill = Color.FromArgb(226, 229, 234);
                label = Ink2();
            }
            else
            {
                fill = Color.FromArgb(240, 241, 245);
                label = Ink2();
            }
            using (GraphicsPath path = Rounded(button.Bounds, 8))
            using (SolidBrush brush = new SolidBrush(fill))
            {
                g.FillPath(brush, path);
            }
            TextRenderer.DrawText(g, button.Label, uiFont, button.Bounds, label,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }

        static Color Ink2()
        {
            return Color.FromArgb(31, 35, 41);
        }

        static GraphicsPath Rounded(Rectangle bounds, int radius)
        {
            GraphicsPath path = new GraphicsPath();
            int size = Math.Min(radius * 2, Math.Min(bounds.Width, bounds.Height));
            if (size <= 0)
            {
                path.AddRectangle(bounds);
                return path;
            }
            path.AddArc(bounds.X, bounds.Y, size, size, 180, 90);
            path.AddArc(bounds.Right - size, bounds.Y, size, size, 270, 90);
            path.AddArc(bounds.Right - size, bounds.Bottom - size, size, size, 0, 90);
            path.AddArc(bounds.X, bounds.Bottom - size, size, size, 90, 90);
            path.CloseFigure();
            return path;
        }

        // ---- painting ----------------------------------------------------

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.InterpolationMode = InterpolationMode.NearestNeighbor;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(Snapshot, new Rectangle(0, 0, ClientSize.Width, ClientSize.Height));
            using (SolidBrush dim = new SolidBrush(Color.FromArgb(118, 0, 0, 0)))
            {
                g.FillRectangle(dim, ClientRectangle);
            }
            if (HasRegion)
            {
                Rectangle source = SourceRegion();
                g.DrawImage(Snapshot, region, source, GraphicsUnit.Pixel);
                using (Pen border = new Pen(Brand, 1f))
                {
                    g.DrawRectangle(border, region.X, region.Y, Math.Max(1, region.Width - 1), Math.Max(1, region.Height - 1));
                }
                Region previous = g.Clip;
                g.SetClip(region);
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.TranslateTransform(region.X, region.Y);
                DrawAnnotations(g, true);
                g.ResetTransform();
                g.Clip = previous;
                g.SmoothingMode = SmoothingMode.None;
                DrawSizeBadge(g, source);
            }
            DrawBar(g);
        }

        void DrawSizeBadge(Graphics g, Rectangle source)
        {
            string label = source.Width.ToString() + " " + (char)0x00D7 + " " + source.Height.ToString();
            Size text = TextRenderer.MeasureText(label, uiFont);
            int width = text.Width + 12;
            int height = text.Height + 4;
            int left = region.X;
            int top = region.Y - height - 6;
            if (top < 6) top = Math.Min(ClientSize.Height - height - 6, region.Bottom + 6);
            if (left + width > ClientSize.Width - 6) left = ClientSize.Width - width - 6;
            if (left < 6) left = 6;
            using (GraphicsPath path = Rounded(new Rectangle(left, top, width, height), 4))
            using (SolidBrush fill = new SolidBrush(Color.FromArgb(214, 24, 26, 30)))
            {
                g.FillPath(fill, path);
            }
            TextRenderer.DrawText(g, label, uiFont, new Rectangle(left, top, width, height), Color.White,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }

        // ---- input -------------------------------------------------------

        string ButtonAt(Point point)
        {
            for (int i = 0; i < buttons.Count; i++)
            {
                HitButton button = buttons[i];
                if (button.Enabled && button.Bounds.Contains(point)) return button.Id;
            }
            return null;
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            if (e.Button == MouseButtons.Right)
            {
                session.Cancel();
                return;
            }
            if (e.Button != MouseButtons.Left) return;
            LayoutBar();
            string id = ButtonAt(e.Location);
            if (id != null)
            {
                ClickButton(id);
                return;
            }
            if (!HasRegion)
            {
                for (int i = 0; i < session.Forms.Count; i++)
                {
                    if (session.Forms[i] != this) session.Forms[i].ClearRegion();
                }
                CloseEditor(true);
                annotations.Clear();
                draft = null;
                tool = ToolKind.None;
                regionDragging = true;
                regionAnchor = ClampToClient(e.Location);
                region = new Rectangle(regionAnchor.X, regionAnchor.Y, 0, 0);
                Invalidate();
                return;
            }
            if (!region.Contains(e.Location)) return;
            if (tool == ToolKind.Marker)
            {
                Annotation marker = new Annotation();
                marker.Kind = ToolKind.Marker;
                marker.Position = ToLocal(e.Location);
                marker.Number = NextMarkerNumber();
                annotations.Add(marker);
                Invalidate();
                return;
            }
            if (tool == ToolKind.Text)
            {
                OpenEditor(e.Location);
                return;
            }
            if (tool == ToolKind.None) return;
            shapeDragging = true;
            shapeStart = ClampToRegion(e.Location);
            draft = NewDraft(shapeStart);
            Invalidate();
        }

        void ClickButton(string id)
        {
            if (id == "cancel")
            {
                session.Cancel();
                return;
            }
            if (id == "pin")
            {
                if (HasRegion) session.Confirm(this, "pin");
                return;
            }
            if (id == "copy")
            {
                if (HasRegion) session.Confirm(this, "copy");
                return;
            }
            if (id == "send")
            {
                if (HasRegion) session.Confirm(this, "send");
                return;
            }
            if (id == "undo")
            {
                Undo();
                return;
            }
            if (id == "reselect")
            {
                Reselect();
                return;
            }
            if (id.StartsWith("size:"))
            {
                int size;
                if (int.TryParse(id.Substring(5), out size)) textSize = size;
                Invalidate();
                return;
            }
            if (id.StartsWith("tool:"))
            {
                string name = id.Substring(5);
                ToolKind next = ToolKind.None;
                if (name == "Rect") next = ToolKind.Rect;
                else if (name == "Ellipse") next = ToolKind.Ellipse;
                else if (name == "Arrow") next = ToolKind.Arrow;
                else if (name == "Text") next = ToolKind.Text;
                else if (name == "Marker") next = ToolKind.Marker;
                tool = tool == next ? ToolKind.None : next;
                Invalidate();
            }
        }

        Annotation NewDraft(Point start)
        {
            Annotation a = new Annotation();
            a.Kind = tool;
            a.Start = ToLocal(start);
            a.End = ToLocal(start);
            a.Bounds = new Rectangle(a.Start.X, a.Start.Y, 0, 0);
            return a;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (regionDragging)
            {
                Point point = ClampToClient(e.Location);
                region = new Rectangle(
                    Math.Min(regionAnchor.X, point.X),
                    Math.Min(regionAnchor.Y, point.Y),
                    Math.Abs(point.X - regionAnchor.X),
                    Math.Abs(point.Y - regionAnchor.Y));
                Invalidate();
                return;
            }
            if (shapeDragging && draft != null)
            {
                Point point = ClampToRegion(e.Location);
                draft.End = ToLocal(point);
                if (draft.Kind == ToolKind.Rect || draft.Kind == ToolKind.Ellipse)
                {
                    int left = Math.Min(shapeStart.X, point.X) - region.X;
                    int top = Math.Min(shapeStart.Y, point.Y) - region.Y;
                    draft.Bounds = new Rectangle(left, top,
                        Math.Abs(point.X - shapeStart.X), Math.Abs(point.Y - shapeStart.Y));
                }
                Invalidate();
                return;
            }
            LayoutBar();
            string next = ButtonAt(e.Location);
            if (next != hoverId)
            {
                hoverId = next;
                Cursor = next == null ? Cursors.Cross : Cursors.Hand;
                Invalidate();
            }
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            if (regionDragging)
            {
                regionDragging = false;
                if (!HasRegion) region = Rectangle.Empty;
                Invalidate();
                return;
            }
            if (!shapeDragging || draft == null) return;
            shapeDragging = false;
            bool keep = draft.Kind == ToolKind.Arrow
                ? Distance(draft.Start, draft.End) >= 8
                : draft.Bounds.Width >= 4 && draft.Bounds.Height >= 4;
            if (keep) annotations.Add(draft);
            draft = null;
            Invalidate();
        }

        static double Distance(Point a, Point b)
        {
            double dx = a.X - b.X;
            double dy = a.Y - b.Y;
            return Math.Sqrt(dx * dx + dy * dy);
        }

        protected override void OnMouseDoubleClick(MouseEventArgs e)
        {
            base.OnMouseDoubleClick(e);
            if (tool == ToolKind.None && HasRegion) session.Confirm(this, "send");
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (editor != null && editor.Focused) return;
            if (e.KeyCode == Keys.Escape)
            {
                e.Handled = true;
                session.Cancel();
                return;
            }
            if (e.Control && e.KeyCode == Keys.Z)
            {
                e.Handled = true;
                Undo();
                return;
            }
            if (e.KeyCode == Keys.Enter)
            {
                e.Handled = true;
                if (HasRegion) session.Confirm(this, "send");
            }
        }

        Point ClampToClient(Point point)
        {
            return new Point(
                Math.Max(0, Math.Min(ClientSize.Width - 1, point.X)),
                Math.Max(0, Math.Min(ClientSize.Height - 1, point.Y)));
        }

        public void ScheduleDemo(int delayMs)
        {
            Timer timer = new Timer();
            timer.Interval = Math.Max(200, delayMs);
            timer.Tick += delegate(object sender, EventArgs args)
            {
                timer.Stop();
                timer.Dispose();
                int width = Math.Min(480, Math.Max(80, ClientSize.Width - 200));
                int height = Math.Min(320, Math.Max(80, ClientSize.Height - 200));
                region = new Rectangle((ClientSize.Width - width) / 2, (ClientSize.Height - height) / 2, width, height);
                Invalidate();
                Update();
                System.Threading.Thread.Sleep(900);
                session.Confirm(this, "send");
            };
            timer.Start();
        }
    }

    /** Pinned copy: a top-most window showing the crop, draggable and zoomable. */
    public static string RunPin(string path, int pinX, int pinY, string hint)
    {
        try
        {
            MakeDpiAware();
            Bitmap image;
            using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
            using (Image loaded = Image.FromStream(stream))
            {
                image = new Bitmap(loaded);
            }
            try { File.Delete(path); } catch { }
            if (image.Width < 1 || image.Height < 1)
            {
                image.Dispose();
                return Failure("the pinned image is empty");
            }
            PinForm form = new PinForm(image, pinX, pinY, hint);
            Application.Run(form);
            image.Dispose();
            return "{\"pinned\":true}";
        }
        catch (Exception error)
        {
            return Failure(error.Message);
        }
    }

    sealed class PinForm : Form
    {
        const float MinimumZoom = 0.2f;
        const float MaximumZoom = 6f;

        readonly Bitmap image;
        readonly string hint;
        readonly Font hintFont = new Font(UIFamily, 12f, FontStyle.Regular, GraphicsUnit.Pixel);
        float zoom = 1f;
        bool dragging;
        Point dragCursor;
        Point dragWindow;
        bool showHint;
        Timer hintTimer;

        public PinForm(Bitmap image, int x, int y, string hint)
        {
            this.image = image;
            this.hint = hint == null ? "" : hint;

            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None;
            TopMost = true;
            BackColor = Color.Black;
            DoubleBuffered = true;
            KeyPreview = true;
            Cursor = Cursors.SizeAll;
            Text = "dsh-screenshot-pin";
            Size = new Size(image.Width, image.Height);
            // The window is the image: no transparent margin can swallow clicks.
            Location = x == int.MinValue || y == int.MinValue ? Cursor.Position : new Point(x, y);
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint, true);
            SetStyle(ControlStyles.StandardDoubleClick, true);
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            // Enforce the exact physical rectangle: a scaled monitor can otherwise
            // resize the window on creation and leave a transparent margin.
            SetWindowPos(Handle, new IntPtr(-1), Left, Top, Width, Height, 0x0040);
            if (hint.Length == 0) return;
            showHint = true;
            hintTimer = new Timer();
            hintTimer.Interval = 3200;
            hintTimer.Tick += delegate(object sender, EventArgs args)
            {
                hintTimer.Stop();
                hintTimer.Dispose();
                showHint = false;
                Invalidate();
            };
            hintTimer.Start();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.InterpolationMode = zoom >= 1f ? InterpolationMode.NearestNeighbor : InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(image, new Rectangle(0, 0, ClientSize.Width, ClientSize.Height));
            using (Pen border = new Pen(Color.FromArgb(110, 20, 20, 22), 1f))
            {
                g.DrawRectangle(border, 0, 0, Math.Max(1, ClientSize.Width - 1), Math.Max(1, ClientSize.Height - 1));
            }
            if (showHint) DrawHint(g);
        }

        void DrawHint(Graphics g)
        {
            Size text = TextRenderer.MeasureText(hint, hintFont);
            int width = text.Width + 16;
            int height = text.Height + 8;
            int left = Math.Max(2, (ClientSize.Width - width) / 2);
            int top = Math.Max(2, ClientSize.Height - height - 10);
            Rectangle bounds = new Rectangle(left, top, width, height);
            using (GraphicsPath path = Rounded(bounds, 6))
            using (SolidBrush fill = new SolidBrush(Color.FromArgb(210, 22, 24, 28)))
            {
                g.FillPath(fill, path);
            }
            TextRenderer.DrawText(g, hint, hintFont, bounds, Color.White,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        }

        static GraphicsPath Rounded(Rectangle bounds, int radius)
        {
            GraphicsPath path = new GraphicsPath();
            int size = Math.Min(radius * 2, Math.Min(bounds.Width, bounds.Height));
            if (size <= 0)
            {
                path.AddRectangle(bounds);
                return path;
            }
            path.AddArc(bounds.X, bounds.Y, size, size, 180, 90);
            path.AddArc(bounds.Right - size, bounds.Y, size, size, 270, 90);
            path.AddArc(bounds.Right - size, bounds.Bottom - size, size, size, 0, 90);
            path.AddArc(bounds.X, bounds.Bottom - size, size, size, 90, 90);
            path.CloseFigure();
            return path;
        }

        void ApplyZoom(float next)
        {
            next = Math.Max(MinimumZoom, Math.Min(MaximumZoom, next));
            if (Math.Abs(next - zoom) < 0.01f) return;
            Point center = new Point(Left + Width / 2, Top + Height / 2);
            zoom = next;
            Size = new Size(
                Math.Max(16, (int)Math.Round(image.Width * zoom)),
                Math.Max(16, (int)Math.Round(image.Height * zoom)));
            Location = new Point(center.X - Width / 2, center.Y - Height / 2);
            Invalidate();
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            if (e.Button == MouseButtons.Right)
            {
                Close();
                return;
            }
            if (e.Button != MouseButtons.Left) return;
            dragging = true;
            dragCursor = Cursor.Position;
            dragWindow = Location;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (!dragging) return;
            Point now = Cursor.Position;
            Location = new Point(dragWindow.X + now.X - dragCursor.X, dragWindow.Y + now.Y - dragCursor.Y);
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            dragging = false;
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            base.OnMouseWheel(e);
            ApplyZoom(e.Delta > 0 ? zoom * 1.1f : zoom / 1.1f);
        }

        protected override void OnDoubleClick(EventArgs e)
        {
            base.OnDoubleClick(e);
            Close();
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (e.KeyCode == Keys.Escape || e.KeyCode == Keys.Delete)
            {
                e.Handled = true;
                Close();
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                hintFont.Dispose();
                if (hintTimer != null) hintTimer.Dispose();
            }
            base.Dispose(disposing);
        }
    }
}
'@

Add-Type -TypeDefinition $signature -ReferencedAssemblies System.dll, System.Core.dll, System.Drawing.dll, System.Windows.Forms.dll

if ($CompileOnly) {
  [Console]::Out.WriteLine('__DSH_PICK__{"cancelled":true,"compiled":true}')
  exit 0
}

# Pinned-copy mode: the Host starts this process detached, so it outlives the
# overlay; the image arrives as a PNG file and is deleted right after loading.
if ($Pin -ne '') {
  $pinned = [DshScreenPicker]::RunPin($Pin, $PinX, $PinY, $PinHint)
  [Console]::Out.WriteLine('__DSH_PICK__' + $pinned)
  exit 0
}

if ($Config -eq '') {
  [Console]::Error.WriteLine('overlay.ps1: -Config is required unless -Pin or -CompileOnly is used')
  exit 2
}

$settings = Get-Content -LiteralPath $Config -Raw -Encoding UTF8 | ConvertFrom-Json
$labels = $settings.labels

function Read-Label($bag, $name, $fallback) {
  if ($null -eq $bag) { return $fallback }
  $value = $bag.$name
  if ($null -eq $value) { return $fallback }
  $text = [string]$value
  if ($text -eq '') { return $fallback }
  return $text
}

[DshScreenPicker]::Hint = Read-Label $labels 'hint' [DshScreenPicker]::Hint
[DshScreenPicker]::HintAnnotate = Read-Label $labels 'hintAnnotate' [DshScreenPicker]::HintAnnotate
[DshScreenPicker]::CancelText = Read-Label $labels 'cancel' [DshScreenPicker]::CancelText
[DshScreenPicker]::ConfirmText = Read-Label $labels 'confirm' [DshScreenPicker]::ConfirmText
[DshScreenPicker]::RectText = Read-Label $labels 'rect' [DshScreenPicker]::RectText
[DshScreenPicker]::EllipseText = Read-Label $labels 'ellipse' [DshScreenPicker]::EllipseText
[DshScreenPicker]::ArrowText = Read-Label $labels 'arrow' [DshScreenPicker]::ArrowText
[DshScreenPicker]::TextText = Read-Label $labels 'text' [DshScreenPicker]::TextText
[DshScreenPicker]::MarkerText = Read-Label $labels 'marker' [DshScreenPicker]::MarkerText
[DshScreenPicker]::UndoText = Read-Label $labels 'undo' [DshScreenPicker]::UndoText
[DshScreenPicker]::ReselectText = Read-Label $labels 'reselect' [DshScreenPicker]::ReselectText
[DshScreenPicker]::PinText = Read-Label $labels 'pin' [DshScreenPicker]::PinText
[DshScreenPicker]::CopyText = Read-Label $labels 'copy' [DshScreenPicker]::CopyText
[DshScreenPicker]::SendText = Read-Label $labels 'send' [DshScreenPicker]::SendText
[DshScreenPicker]::PinHint = Read-Label $labels 'pinHint' [DshScreenPicker]::PinHint

$json = [DshScreenPicker]::Run([string]$settings.output, [string]$settings.result, $Demo)
[Console]::Out.WriteLine('__DSH_PICK__' + $json)
exit 0
