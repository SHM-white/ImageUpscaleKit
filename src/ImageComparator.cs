using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Windows.Forms;

namespace ImageUpscaleKit.UI
{
    public enum CompareViewMode
    {
        SideBySide = 0,
        SplitSlider = 1,
        RoiZoom = 2
    }

    public enum ImageOverrideMode
    {
        None = 0,
        OriginalOnly = 1,
        ResultOnly = 2
    }

    public sealed class ImagePyramid : IDisposable
    {
        private const int MaxLevels = 4;
        private readonly List<Bitmap> _levels = new List<Bitmap>(MaxLevels);
        private bool _disposed;

        public string FilePath { get; private set; }
        public int OriginalWidth { get; private set; }
        public int OriginalHeight { get; private set; }
        public long FileSizeBytes { get; private set; }
        public bool HasAlpha { get; private set; }
        public int LevelCount { get { return _levels.Count; } }

        private ImagePyramid() { }

        public static ImagePyramid Load(string filePath)
        {
            if (string.IsNullOrWhiteSpace(filePath))
                throw new ArgumentException("Image path is empty.", nameof(filePath));
            var pyramid = new ImagePyramid { FilePath = Path.GetFullPath(filePath) };
            try
            {
                using (var stream = new FileStream(pyramid.FilePath, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
                using (var src = Image.FromStream(stream, false, true))
                {
                    int width = src.Width;
                    int height = src.Height;
                    if (width <= 0 || height <= 0 || (long)width * height > int.MaxValue / 4)
                        throw new InvalidDataException($"Unsupported 32-bit preview dimensions: {width}x{height} ({pyramid.FilePath}).");

                    pyramid.OriginalWidth = width;
                    pyramid.OriginalHeight = height;
                    pyramid.FileSizeBytes = stream.Length;
                    pyramid.HasAlpha = Image.IsAlphaPixelFormat(src.PixelFormat) ||
                                       (src.Flags & (int)(ImageFlags.HasAlpha | ImageFlags.HasTranslucent)) != 0;
                    pyramid.AddLevel(src, width, height, false);
                }

                // Build smaller levels from owned pixels after releasing the source file.
                var previous = pyramid._levels[0];
                while ((previous.Width > 2048 || previous.Height > 2048) && pyramid._levels.Count < MaxLevels)
                {
                    previous = pyramid.AddLevel(previous, Math.Max(1, previous.Width / 2), Math.Max(1, previous.Height / 2), true);
                }
                return pyramid;
            }
            catch
            {
                pyramid.Dispose();
                throw;
            }
        }

        private Bitmap AddLevel(Image source, int width, int height, bool reduce)
        {
            var bitmap = new Bitmap(width, height, PixelFormat.Format32bppPArgb);
            _levels.Add(bitmap);
            bitmap.SetResolution(96f, 96f);
            using (var graphics = Graphics.FromImage(bitmap))
            using (var edges = new ImageAttributes())
            {
                edges.SetWrapMode(WrapMode.TileFlipXY);
                graphics.CompositingMode = CompositingMode.SourceCopy;
                graphics.InterpolationMode = reduce ? InterpolationMode.HighQualityBicubic : InterpolationMode.NearestNeighbor;
                graphics.PixelOffsetMode = PixelOffsetMode.Half;
                graphics.DrawImage(source, new Rectangle(0, 0, width, height),
                    0, 0, source.Width, source.Height, GraphicsUnit.Pixel, edges);
            }
            return bitmap;
        }

        public Bitmap SelectLevel(float displayedWidth)
        {
            return SelectLevel(displayedWidth, displayedWidth / OriginalWidth * OriginalHeight);
        }

        internal Bitmap SelectLevel(float displayedWidth, float displayedHeight)
        {
            if (_disposed || _levels.Count == 0)
                return null;
            if (!(displayedWidth > 0f && displayedHeight > 0f))
                return _levels[0];

            for (int i = _levels.Count - 1; i >= 0; i--)
            {
                if (_levels[i].Width >= displayedWidth * 0.95f && _levels[i].Height >= displayedHeight * 0.95f)
                    return _levels[i];
            }
            return _levels[0];
        }

        public void Dispose()
        {
            if (_disposed)
                return;
            _disposed = true;
            foreach (var bmp in _levels)
            {
                bmp?.Dispose();
            }
            _levels.Clear();
        }
    }

    public sealed class ComparatorResultItem
    {
        public string Id { get; set; }
        public string Label { get; set; }
        public string Engine { get; set; }
        public string Model { get; set; }
        public string FilePath { get; set; }
        public int Width { get; set; }
        public int Height { get; set; }
        public long FileSizeBytes { get; set; }
        public double ElapsedMs { get; set; }
        public string Notes { get; set; }
    }

    public sealed class ViewportState
    {
        private const double MinimumFitZoom = 1.0 / int.MaxValue;
        internal const double MaximumZoom = 64.0;
        private double _zoom = 1.0;
        private double _centerU = 0.5;
        private double _centerV = 0.5;

        public double Zoom
        {
            get { return _zoom; }
            set { if (double.IsFinite(value)) _zoom = Math.Clamp(value, MinimumFitZoom, MaximumZoom); }
        }

        public double CenterU
        {
            get { return _centerU; }
            set { if (double.IsFinite(value)) _centerU = Math.Clamp(value, -0.5, 1.5); }
        }

        public double CenterV
        {
            get { return _centerV; }
            set { if (double.IsFinite(value)) _centerV = Math.Clamp(value, -0.5, 1.5); }
        }

        public ViewportState Clone()
        {
            return new ViewportState
            {
                Zoom = Zoom,
                CenterU = CenterU,
                CenterV = CenterV
            };
        }
    }

    public class ImageComparatorControl : Control
    {
        private const TextFormatFlags HudTextFlags = TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix |
            TextFormatFlags.EndEllipsis | TextFormatFlags.VerticalCenter | TextFormatFlags.PreserveGraphicsClipping;
        private enum DragMode
        {
            None,
            PanLeft,
            PanRight,
            SplitDivider,
            RoiMove,
            RoiCreate,
            RoiResize,
            RoiDetailPan
        }

        private enum RoiHandle
        {
            None,
            TopLeft,
            Top,
            TopRight,
            Right,
            BottomRight,
            Bottom,
            BottomLeft,
            Left
        }

        private ImagePyramid _original;
        private readonly List<ComparatorResultItem> _results = new List<ComparatorResultItem>();
        private readonly Dictionary<int, ImagePyramid> _resultCache = new Dictionary<int, ImagePyramid>();
        private int _activeResultIndex = -1;

        private CompareViewMode _viewMode = CompareViewMode.SideBySide;
        private ImageOverrideMode _overrideMode = ImageOverrideMode.None;
        private bool _syncViewports = true;
        private bool _pixelPerfectZoom = true;
        private double _splitRatio = 0.5;
        private RectangleF _roiNormalized = new RectangleF(0.35f, 0.35f, 0.30f, 0.30f);
        private double _roiZoomFactor = 1.0;

        private readonly ViewportState _leftViewport = new ViewportState();
        private readonly ViewportState _rightViewport = new ViewportState();

        private DragMode _dragMode = DragMode.None;
        private RoiHandle _activeRoiHandle = RoiHandle.None;
        private Point _dragStartPoint;
        private double _dragStartCenterU;
        private double _dragStartCenterV;
        private RectangleF _dragStartRoi;
        private PointF _dragCreateAnchorNorm;

        private Bitmap _checkerTile;
        private TextureBrush _checkerBrush;
        private Font _hudFont;
        private Font _emptyFont;
        private Brush _hudBgBrush;
        private Pen _dividerPen;
        private Pen _roiPen;
        private Pen _roiShadowPen;

        public event EventHandler ViewStateChanged;
        public event EventHandler SelectedResultChanged;

        public ImageComparatorControl()
        {
            SetStyle(
                ControlStyles.AllPaintingInWmPaint |
                ControlStyles.UserPaint |
                ControlStyles.OptimizedDoubleBuffer |
                ControlStyles.ResizeRedraw |
                ControlStyles.Selectable,
                true);
            TabStop = true;
            BackColor = Color.FromArgb(30, 30, 30);

            try
            {
                _checkerTile = BuildCheckerBitmap();
                _checkerBrush = new TextureBrush(_checkerTile, WrapMode.Tile);
                _hudFont = new Font("Segoe UI", 8.5f, FontStyle.Regular);
                _emptyFont = new Font("Segoe UI", 10.5f, FontStyle.Regular);
                _hudBgBrush = new SolidBrush(Color.FromArgb(185, 18, 18, 22));
                _dividerPen = new Pen(Color.FromArgb(230, 255, 255, 255), 2f);
                _roiPen = new Pen(Color.FromArgb(255, 0, 210, 255), 2f);
                _roiShadowPen = new Pen(Color.FromArgb(180, 0, 0, 0), 4f);
            }
            catch
            {
                Dispose();
                throw;
            }
        }

        private static Bitmap BuildCheckerBitmap()
        {
            var bmp = new Bitmap(16, 16, PixelFormat.Format32bppPArgb);
            try
            {
                using (var g = Graphics.FromImage(bmp))
                using (var light = new SolidBrush(Color.FromArgb(74, 74, 78)))
                using (var dark = new SolidBrush(Color.FromArgb(54, 54, 58)))
                {
                    g.FillRectangle(light, 0, 0, 8, 8);
                    g.FillRectangle(dark, 8, 0, 8, 8);
                    g.FillRectangle(dark, 0, 8, 8, 8);
                    g.FillRectangle(light, 8, 8, 8, 8);
                }
                return bmp;
            }
            catch
            {
                bmp.Dispose();
                throw;
            }
        }

        public CompareViewMode ViewMode
        {
            get { return _viewMode; }
            set
            {
                if (_viewMode != value)
                {
                    _viewMode = value;
                    Invalidate();
                    OnViewStateChanged();
                }
            }
        }

        public ImageOverrideMode OverrideMode
        {
            get { return _overrideMode; }
            set
            {
                if (_overrideMode != value)
                {
                    _overrideMode = value;
                    Invalidate();
                    OnViewStateChanged();
                }
            }
        }

        public bool SyncViewports
        {
            get { return _syncViewports; }
            set
            {
                if (_syncViewports != value)
                {
                    _syncViewports = value;
                    if (_syncViewports)
                    {
                        _rightViewport.Zoom = _leftViewport.Zoom;
                        _rightViewport.CenterU = _leftViewport.CenterU;
                        _rightViewport.CenterV = _leftViewport.CenterV;
                    }
                    Invalidate();
                    OnViewStateChanged();
                }
            }
        }

        public bool PixelPerfectZoom
        {
            get { return _pixelPerfectZoom; }
            set
            {
                if (_pixelPerfectZoom != value)
                {
                    _pixelPerfectZoom = value;
                    Invalidate();
                    OnViewStateChanged();
                }
            }
        }

        public double SplitRatio
        {
            get { return _splitRatio; }
            set
            {
                if (!double.IsFinite(value))
                    return;
                double clamped = Math.Clamp(value, 0.02, 0.98);
                if (Math.Abs(_splitRatio - clamped) > 1e-6)
                {
                    _splitRatio = clamped;
                    Invalidate();
                    OnViewStateChanged();
                }
            }
        }

        public RectangleF RoiNormalized
        {
            get { return _roiNormalized; }
            set
            {
                _roiNormalized = ClampRoi(value);
                Invalidate();
                OnViewStateChanged();
            }
        }

        public double RoiZoomFactor
        {
            get { return _roiZoomFactor; }
            set
            {
                if (!double.IsFinite(value))
                    return;
                double clamped = Math.Clamp(value, 0.25, 16.0);
                if (Math.Abs(_roiZoomFactor - clamped) > 1e-6)
                {
                    _roiZoomFactor = clamped;
                    Invalidate();
                    OnViewStateChanged();
                }
            }
        }

        public ViewportState LeftViewport { get { return _leftViewport; } }
        public ViewportState RightViewport { get { return _syncViewports ? _leftViewport : _rightViewport; } }

        public ImagePyramid OriginalImage { get { return _original; } }
        public ImagePyramid ActiveResultImage { get { return GetActiveResultPyramid(); } }
        public int ResultCount { get { return _results.Count; } }
        public int ActiveResultIndex { get { return _activeResultIndex; } }
        public ComparatorResultItem ActiveResultItem
        {
            get
            {
                if (_activeResultIndex >= 0 && _activeResultIndex < _results.Count)
                    return _results[_activeResultIndex];
                return null;
            }
        }

        public IReadOnlyList<ComparatorResultItem> Results
        {
            get { return _results.AsReadOnly(); }
        }

        public int ReferenceWidth
        {
            get
            {
                var res = GetActiveResultPyramid();
                if (res != null) return res.OriginalWidth;
                if (_original != null) return _original.OriginalWidth;
                return 0;
            }
        }

        public int ReferenceHeight
        {
            get
            {
                var res = GetActiveResultPyramid();
                if (res != null) return res.OriginalHeight;
                if (_original != null) return _original.OriginalHeight;
                return 0;
            }
        }

        public Rectangle SideBySideLeftPane
        {
            get
            {
                int gap = Math.Min(ScalePixels(4), ClientSize.Width / 3);
                return new Rectangle(0, 0, (ClientSize.Width - gap + 1) / 2, ClientSize.Height);
            }
        }

        public Rectangle SideBySideRightPane
        {
            get
            {
                int gap = Math.Min(ScalePixels(4), ClientSize.Width / 3);
                int rightX = SideBySideLeftPane.Right + gap;
                return new Rectangle(rightX, 0, ClientSize.Width - rightX, ClientSize.Height);
            }
        }

        public Rectangle SplitPane
        {
            get { return ClientRectangle; }
        }

        public Rectangle RoiOverviewPane
        {
            get
            {
                int width = ClientSize.Width;
                int overviewWidth = Math.Max(ScalePixels(120), (int)Math.Round(width * 0.38));
                return new Rectangle(0, 0, Math.Min(overviewWidth, (width + 1) / 2), ClientSize.Height);
            }
        }

        public Rectangle RoiOriginalPane
        {
            get
            {
                int overviewRight = RoiOverviewPane.Right;
                int remaining = ClientSize.Width - overviewRight;
                int gap = Math.Min(ScalePixels(4), remaining / 4);
                return new Rectangle(overviewRight + gap, 0, (remaining - gap * 2 + 1) / 2, ClientSize.Height);
            }
        }

        public Rectangle RoiResultPane
        {
            get
            {
                int gap = Math.Min(ScalePixels(4), (ClientSize.Width - RoiOverviewPane.Right) / 4);
                int left = RoiOriginalPane.Right + gap;
                return new Rectangle(left, 0, ClientSize.Width - left, ClientSize.Height);
            }
        }

        private ImagePyramid GetActiveResultPyramid()
        {
            return GetResultPyramid(_activeResultIndex);
        }

        private ImagePyramid GetResultPyramid(int index)
        {
            if (index < 0 || index >= _results.Count)
                return null;

            ImagePyramid cached;
            if (_resultCache.TryGetValue(index, out cached))
                return cached;

            cached = LoadResultPyramid(_results[index]);
            CacheResultPyramid(index, cached);
            return cached;
        }

        private void CacheResultPyramid(int index, ImagePyramid image)
        {
            // Keep the selected result and one alternate so visiting every result does not retain every pyramid.
            int obsoleteIndex = -1;
            foreach (int key in _resultCache.Keys)
            {
                if (key != index && key != _activeResultIndex)
                {
                    obsoleteIndex = key;
                    break;
                }
            }
            if (_resultCache.Count >= 2 && obsoleteIndex >= 0)
            {
                _resultCache[obsoleteIndex].Dispose();
                _resultCache.Remove(obsoleteIndex);
            }
            _resultCache[index] = image;
        }

        private static ImagePyramid LoadResultPyramid(ComparatorResultItem item)
        {
            var image = ImagePyramid.Load(item.FilePath);
            item.Width = image.OriginalWidth;
            item.Height = image.OriginalHeight;
            item.FileSizeBytes = image.FileSizeBytes;
            return image;
        }

        public void LoadOriginal(string filePath)
        {
            ThrowIfDisposed();
            bool hadAny = _original != null || GetActiveResultPyramid() != null;
            int oldRefW = ReferenceWidth;
            double oldLeftW = oldRefW * _leftViewport.Zoom;
            double oldRightW = oldRefW * _rightViewport.Zoom;

            var next = string.IsNullOrWhiteSpace(filePath) ? null : ImagePyramid.Load(filePath);
            _original?.Dispose();
            _original = next;

            if (!hadAny && _original != null)
            {
                FitToWindow();
            }
            else if (oldRefW > 0 && ReferenceWidth > 0)
            {
                _leftViewport.Zoom = oldLeftW / ReferenceWidth;
                _rightViewport.Zoom = oldRightW / ReferenceWidth;
            }

            Invalidate();
            OnViewStateChanged();
        }

        public void LoadResult(string filePath, string label = null)
        {
            if (string.IsNullOrWhiteSpace(filePath))
            {
                SetResults(Array.Empty<ComparatorResultItem>(), -1);
                return;
            }

            var item = new ComparatorResultItem
            {
                Id = Guid.NewGuid().ToString("N"),
                Label = string.IsNullOrWhiteSpace(label) ? Path.GetFileName(filePath) : label,
                FilePath = Path.GetFullPath(filePath)
            };
            SetResults(new[] { item }, 0);
        }

        public void SetResults(System.Collections.IEnumerable items, int selectIndex = 0)
        {
            ThrowIfDisposed();
            int oldRefW = ReferenceWidth;
            double oldLeftW = oldRefW > 0 ? oldRefW * _leftViewport.Zoom : 0.0;
            double oldRightW = oldRefW > 0 ? oldRefW * _rightViewport.Zoom : 0.0;

            var next = new List<ComparatorResultItem>();
            if (items != null)
            {
                foreach (var obj in items)
                {
                    var it = obj as ComparatorResultItem;
                    if (it != null)
                        next.Add(it);
                }
            }

            int nextIndex = next.Count == 0 ? -1 : Math.Max(0, Math.Min(next.Count - 1, selectIndex));
            var nextImage = nextIndex < 0 ? null : LoadResultPyramid(next[nextIndex]);
            DisposeResultCache();
            _results.Clear();
            _results.AddRange(next);
            _activeResultIndex = nextIndex;
            if (nextImage != null)
                CacheResultPyramid(nextIndex, nextImage);

            if (oldRefW == 0 && ReferenceWidth > 0)
            {
                FitToWindow();
            }
            else if (oldLeftW > 0 && ReferenceWidth > 0)
            {
                _leftViewport.Zoom = oldLeftW / ReferenceWidth;
                _rightViewport.Zoom = oldRightW / ReferenceWidth;
            }

            Invalidate();
            OnSelectedResultChanged();
            OnViewStateChanged();
        }

        public void AddOrUpdateResult(ComparatorResultItem item, bool select = true)
        {
            ThrowIfDisposed();
            if (item == null)
                return;

            int existing = -1;
            for (int i = 0; i < _results.Count; i++)
            {
                if ((!string.IsNullOrEmpty(item.Id) && _results[i].Id == item.Id) ||
                    (!string.IsNullOrEmpty(item.FilePath) && string.Equals(_results[i].FilePath, item.FilePath, StringComparison.OrdinalIgnoreCase)))
                {
                    existing = i;
                    break;
                }
            }

            int oldRefW = ReferenceWidth;
            double oldLeftW = oldRefW > 0 ? oldRefW * _leftViewport.Zoom : 0.0;
            double oldRightW = oldRefW > 0 ? oldRefW * _rightViewport.Zoom : 0.0;

            bool willDisplay = select || _activeResultIndex < 0 || existing == _activeResultIndex;
            var nextImage = willDisplay ? LoadResultPyramid(item) : null;
            if (existing >= 0)
            {
                if (_resultCache.TryGetValue(existing, out var oldPyr))
                {
                    oldPyr?.Dispose();
                    _resultCache.Remove(existing);
                }
                _results[existing] = item;
                if (willDisplay)
                    CacheResultPyramid(existing, nextImage);
                if (select)
                    _activeResultIndex = existing;
            }
            else
            {
                _results.Add(item);
                if (willDisplay)
                    CacheResultPyramid(_results.Count - 1, nextImage);
                if (select || _activeResultIndex < 0)
                    _activeResultIndex = _results.Count - 1;
            }

            GetActiveResultPyramid();
            if (oldRefW == 0 && ReferenceWidth > 0)
            {
                FitToWindow();
            }
            else if (oldLeftW > 0 && ReferenceWidth > 0)
            {
                _leftViewport.Zoom = oldLeftW / ReferenceWidth;
                _rightViewport.Zoom = oldRightW / ReferenceWidth;
            }

            Invalidate();
            OnSelectedResultChanged();
            OnViewStateChanged();
        }

        public void SelectResult(int index)
        {
            ThrowIfDisposed();
            if (_results.Count == 0)
            {
                _activeResultIndex = -1;
                Invalidate();
                OnSelectedResultChanged();
                OnViewStateChanged();
                return;
            }

            int clamped = Math.Max(0, Math.Min(_results.Count - 1, index));
            int oldRefW = ReferenceWidth;
            double oldLeftW = oldRefW > 0 ? oldRefW * _leftViewport.Zoom : 0.0;
            double oldRightW = oldRefW > 0 ? oldRefW * _rightViewport.Zoom : 0.0;

            GetResultPyramid(clamped);
            _activeResultIndex = clamped;

            if (oldLeftW > 0 && ReferenceWidth > 0)
            {
                // Preserve exact physical screen size and normalized framing across 2x/4x switching.
                _leftViewport.Zoom = oldLeftW / ReferenceWidth;
                _rightViewport.Zoom = oldRightW / ReferenceWidth;
            }

            Invalidate();
            OnSelectedResultChanged();
            OnViewStateChanged();
        }

        public void ClearAll()
        {
            _original?.Dispose();
            _original = null;
            DisposeResultCache();
            _results.Clear();
            _activeResultIndex = -1;
            _leftViewport.Zoom = 1.0;
            _leftViewport.CenterU = 0.5;
            _leftViewport.CenterV = 0.5;
            _rightViewport.Zoom = 1.0;
            _rightViewport.CenterU = 0.5;
            _rightViewport.CenterV = 0.5;
            Invalidate();
            OnSelectedResultChanged();
            OnViewStateChanged();
        }

        private void ThrowIfDisposed()
        {
            if (IsDisposed)
                throw new ObjectDisposedException(nameof(ImageComparatorControl));
        }

        public void FitToWindow()
        {
            int refW = ReferenceWidth;
            int refH = ReferenceHeight;
            if (refW <= 0 || refH <= 0)
                return;

            Rectangle pane = (_viewMode == CompareViewMode.SideBySide && _overrideMode == ImageOverrideMode.None)
                ? SideBySideLeftPane
                : SplitPane;

            double fitZoom = GetFitZoom(pane, refW, refH);

            _leftViewport.Zoom = fitZoom;
            _leftViewport.CenterU = 0.5;
            _leftViewport.CenterV = 0.5;
            _rightViewport.Zoom = fitZoom;
            _rightViewport.CenterU = 0.5;
            _rightViewport.CenterV = 0.5;

            Invalidate();
            OnViewStateChanged();
        }

        public void SetZoomPercent(double percent)
        {
            if (!double.IsFinite(percent))
                return;
            // Continue zooming smoothly from a fit below 2% for unusually large images.
            double minimum = Math.Min(0.02, Math.Min(_leftViewport.Zoom, _rightViewport.Zoom));
            double z = Math.Clamp(percent / 100.0, minimum, ViewportState.MaximumZoom);
            _leftViewport.Zoom = z;
            _rightViewport.Zoom = z;
            Invalidate();
            OnViewStateChanged();
        }

        private double GetFitZoom(Rectangle pane, int width, int height)
        {
            int margin = ScalePixels(24);
            return Math.Min(Math.Max(1, pane.Width - margin) / (double)width,
                            Math.Max(1, pane.Height - margin) / (double)height);
        }

        public void ResetRoi()
        {
            _roiNormalized = new RectangleF(0.35f, 0.35f, 0.30f, 0.30f);
            _roiZoomFactor = 1.0;
            Invalidate();
            OnViewStateChanged();
        }

        public RectangleF ComputeImageRect(Rectangle paneRect, ViewportState vp)
        {
            int refW = ReferenceWidth;
            int refH = ReferenceHeight;
            if (refW <= 0 || refH <= 0 || paneRect.Width <= 0 || paneRect.Height <= 0 || vp == null)
                return RectangleF.Empty;

            float drawW = Math.Max(1f, (float)(refW * vp.Zoom));
            float drawH = Math.Max(1f, (float)(refH * vp.Zoom));
            float cx = paneRect.Left + paneRect.Width * 0.5f;
            float cy = paneRect.Top + paneRect.Height * 0.5f;
            float x = cx - (float)(vp.CenterU * drawW);
            float y = cy - (float)(vp.CenterV * drawH);
            return new RectangleF(x, y, drawW, drawH);
        }

        public PointF ScreenToNormalized(Point clientPt, Rectangle paneRect, ViewportState vp)
        {
            var rect = ComputeImageRect(paneRect, vp);
            if (rect.Width <= 0f || rect.Height <= 0f)
                return new PointF(0.5f, 0.5f);
            float u = (clientPt.X - rect.Left) / rect.Width;
            float v = (clientPt.Y - rect.Top) / rect.Height;
            return new PointF(u, v);
        }

        private RectangleF ComputeOverviewImageRect(Rectangle ovPane)
        {
            int refW = ReferenceWidth;
            int refH = ReferenceHeight;
            if (refW <= 0 || refH <= 0 || ovPane.Width <= 0 || ovPane.Height <= 0)
                return RectangleF.Empty;

            int pad = ScalePixels(12);
            int top = Math.Min(ScalePixels(28), ovPane.Height / 2);
            float availW = Math.Max(1, ovPane.Width - pad * 2);
            float availH = Math.Max(1, ovPane.Height - pad * 2 - top);
            float scale = Math.Min(availW / refW, availH / refH);
            float drawW = Math.Max(1f, refW * scale);
            float drawH = Math.Max(1f, refH * scale);
            float x = ovPane.Left + (ovPane.Width - drawW) * 0.5f;
            float y = ovPane.Top + top + (ovPane.Height - top - drawH) * 0.5f;
            return new RectangleF(x, y, drawW, drawH);
        }

        private RectangleF GetEffectiveDetailRoi()
        {
            var r = ClampRoi(_roiNormalized);
            if (Math.Abs(_roiZoomFactor - 1.0) < 1e-6)
                return r;
            float cx = r.X + r.Width * 0.5f;
            float cy = r.Y + r.Height * 0.5f;
            float nw = Math.Max(0.005f, Math.Min(1.0f, (float)(r.Width / _roiZoomFactor)));
            float nh = Math.Max(0.005f, Math.Min(1.0f, (float)(r.Height / _roiZoomFactor)));
            return ClampRoi(new RectangleF(cx - nw * 0.5f, cy - nh * 0.5f, nw, nh), 0.005f);
        }

        private static RectangleF ClampRoi(RectangleF r, float minimum = 0.01f)
        {
            if (!float.IsFinite(r.X) || !float.IsFinite(r.Y) || !float.IsFinite(r.Width) || !float.IsFinite(r.Height))
                return new RectangleF(0.35f, 0.35f, 0.30f, 0.30f);
            float w = Math.Clamp(r.Width, minimum, 1f);
            float h = Math.Clamp(r.Height, minimum, 1f);
            float x = Math.Clamp(r.X, 0f, 1f - w);
            float y = Math.Clamp(r.Y, 0f, 1f - h);
            return new RectangleF(x, y, w, h);
        }

        private int ScalePixels(int value)
        {
            return Math.Max(1, (int)Math.Round(value * (DeviceDpi / 96.0)));
        }

        private int SplitX(Rectangle pane)
        {
            int inset = Math.Min(ScalePixels(2), pane.Width / 2);
            int x = pane.Left + (int)Math.Round(pane.Width * _splitRatio);
            return Math.Clamp(x, pane.Left + inset, pane.Right - inset);
        }

        protected override void OnPaintBackground(PaintEventArgs e)
        {
            using (var brush = new SolidBrush(BackColor))
                e.Graphics.FillRectangle(brush, e.ClipRectangle);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if (ClientSize.Width <= 0 || ClientSize.Height <= 0)
                return;
            Graphics g = e.Graphics;
            _dividerPen.Width = ScalePixels(2);
            _roiPen.Width = ScalePixels(2);
            _roiShadowPen.Width = ScalePixels(4);

            var res = GetActiveResultPyramid();
            if (_original == null && res == null)
            {
                DrawEmptyState(g);
                return;
            }

            if (_overrideMode != ImageOverrideMode.None)
            {
                PaintOverrideView(g, res);
                return;
            }

            switch (_viewMode)
            {
                case CompareViewMode.SideBySide:
                    PaintSideBySide(g, res);
                    break;
                case CompareViewMode.SplitSlider:
                    PaintSplitSlider(g, res);
                    break;
                case CompareViewMode.RoiZoom:
                    PaintRoiZoom(g, res);
                    break;
            }
        }

        private void DrawEmptyState(Graphics g)
        {
            using (var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            {
                g.DrawString(
                    "请导入或拖入图片进行预览与超分对比\r\n支持：左右并排 | 滑块分割 | 局部放大 (ROI)",
                    _emptyFont,
                    Brushes.Silver,
                    ClientRectangle,
                    sf);
            }
        }

        private void PaintOverrideView(Graphics g, ImagePyramid res)
        {
            var pane = SplitPane;
            var imgRect = ComputeImageRect(pane, _leftViewport);
            bool showOrig = _overrideMode == ImageOverrideMode.OriginalOnly || res == null;
            var target = showOrig ? (_original ?? res) : (res ?? _original);
            string tag = showOrig
                ? FormatHud("原图 [单独预览]", target, _leftViewport.Zoom, false)
                : FormatHud(GetResultDisplayTitle() + " [单独预览]", target, _leftViewport.Zoom, true);

            DrawPyramidInPane(g, pane, target, imgRect);
            DrawHudBadge(g, pane, tag);
        }

        private void PaintSideBySide(Graphics g, ImagePyramid res)
        {
            var leftPane = SideBySideLeftPane;
            var rightPane = SideBySideRightPane;

            var leftRect = ComputeImageRect(leftPane, _leftViewport);
            var rightVp = RightViewport;
            var rightRect = ComputeImageRect(rightPane, rightVp);

            DrawPyramidInPane(g, leftPane, _original, leftRect);
            if (res != null)
            {
                DrawPyramidInPane(g, rightPane, res, rightRect);
            }
            else
            {
                DrawPaneMessage(g, rightPane, "暂无处理结果\r\n处理完成后将在此显示超分对比");
            }

            using (var sepBrush = new SolidBrush(Color.FromArgb(65, 65, 72)))
                g.FillRectangle(sepBrush, leftPane.Right, 0, rightPane.Left - leftPane.Right, ClientSize.Height);

            DrawHudBadge(g, leftPane,
                FormatHud("原图", _original, _leftViewport.Zoom, false));
            if (res != null)
            {
                DrawHudBadge(g, rightPane,
                    FormatHud(GetResultDisplayTitle(), res, rightVp.Zoom, true));
            }
        }

        private void PaintSplitSlider(Graphics g, ImagePyramid res)
        {
            var pane = SplitPane;
            var imgRect = ComputeImageRect(pane, _leftViewport);
            int splitX = SplitX(pane);

            var leftClip = new Rectangle(pane.Left, pane.Top, Math.Max(0, splitX - pane.Left), pane.Height);
            var rightClip = new Rectangle(splitX, pane.Top, Math.Max(0, pane.Right - splitX), pane.Height);

            DrawPyramidInPane(g, leftClip, _original ?? res, imgRect);
            if (res != null)
                DrawPyramidInPane(g, rightClip, res, imgRect);
            else
                DrawPyramidInPane(g, rightClip, _original, imgRect);

            g.DrawLine(_dividerPen, splitX, pane.Top, splitX, pane.Bottom);
            int midY = pane.Top + pane.Height / 2;
            int radius = ScalePixels(13);
            int outer = ScalePixels(7), inner = ScalePixels(2), wing = ScalePixels(4);
            var handleRect = new Rectangle(splitX - radius, midY - radius, 2 * radius, 2 * radius);
            using (var fill = new SolidBrush(Color.FromArgb(225, 36, 128, 235)))
            using (var border = new Pen(Color.White, ScalePixels(2)))
            {
                var state = g.Save();
                try
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    g.FillEllipse(fill, handleRect);
                    g.DrawEllipse(border, handleRect);
                    g.DrawLine(border, splitX - outer, midY, splitX - inner, midY - wing);
                    g.DrawLine(border, splitX - outer, midY, splitX - inner, midY + wing);
                    g.DrawLine(border, splitX + outer, midY, splitX + inner, midY - wing);
                    g.DrawLine(border, splitX + outer, midY, splitX + inner, midY + wing);
                }
                finally
                {
                    g.Restore(state);
                }
            }

            DrawHudBadge(g, new Rectangle(pane.Left, pane.Top, pane.Width / 2, pane.Height),
                "◀ " + FormatHud("原图", _original, _leftViewport.Zoom, false));
            var rightBadgeText = (res != null ? FormatHud(GetResultDisplayTitle(), res, _leftViewport.Zoom, true) : "无结果") + " ▶";
            DrawHudBadge(g, new Rectangle(pane.Left + pane.Width / 2, pane.Top, pane.Width - pane.Width / 2, pane.Height),
                rightBadgeText, true);
        }

        private void PaintRoiZoom(Graphics g, ImagePyramid res)
        {
            var ovPane = RoiOverviewPane;
            var origPane = RoiOriginalPane;
            var resPane = RoiResultPane;

            var ovBase = _original ?? res;
            var ovImgRect = ComputeOverviewImageRect(ovPane);
            DrawPyramidInPane(g, ovPane, ovBase, ovImgRect);

            if (!ovImgRect.IsEmpty)
            {
                var roiScreen = new RectangleF(
                    ovImgRect.Left + _roiNormalized.X * ovImgRect.Width,
                    ovImgRect.Top + _roiNormalized.Y * ovImgRect.Height,
                    _roiNormalized.Width * ovImgRect.Width,
                    _roiNormalized.Height * ovImgRect.Height);

                using (var dimBrush = new SolidBrush(Color.FromArgb(95, 0, 0, 0)))
                {
                    using (var rgn = new Region(ovImgRect))
                    {
                        rgn.Exclude(roiScreen);
                        g.FillRegion(dimBrush, rgn);
                    }
                }

                g.DrawRectangle(_roiShadowPen, roiScreen.X, roiScreen.Y, roiScreen.Width, roiScreen.Height);
                g.DrawRectangle(_roiPen, roiScreen.X, roiScreen.Y, roiScreen.Width, roiScreen.Height);

                foreach (var hr in GetRoiHandleRects(roiScreen))
                {
                    g.FillRectangle(Brushes.White, hr);
                    g.DrawRectangle(Pens.Black, hr.X, hr.Y, hr.Width, hr.Height);
                }
            }

            var effRoi = GetEffectiveDetailRoi();
            DrawRoiDetailPane(g, origPane, _original, effRoi, "原图局部");
            DrawRoiDetailPane(g, resPane, res, effRoi, res != null ? GetResultDisplayTitle() + " 局部" : "暂无结果");

            using (var sepBrush = new SolidBrush(Color.FromArgb(65, 65, 72)))
            {
                g.FillRectangle(sepBrush, ovPane.Right, 0, origPane.Left - ovPane.Right, ClientSize.Height);
                g.FillRectangle(sepBrush, origPane.Right, 0, resPane.Left - origPane.Right, ClientSize.Height);
            }

            DrawHudBadge(g, ovPane, "总览 (拖动或框选局部区域)");
        }

        private void DrawRoiDetailPane(Graphics g, Rectangle pane, ImagePyramid img, RectangleF effRoi, string title)
        {
            if (pane.Width <= 0 || pane.Height <= 0)
                return;
            if (img == null)
            {
                DrawPaneMessage(g, pane, "暂无图像");
                DrawHudBadge(g, pane, title);
                return;
            }

            int srcX = Math.Clamp((int)Math.Floor((double)effRoi.X * img.OriginalWidth), 0, img.OriginalWidth - 1);
            int srcY = Math.Clamp((int)Math.Floor((double)effRoi.Y * img.OriginalHeight), 0, img.OriginalHeight - 1);
            int srcW = Math.Clamp((int)Math.Ceiling(((double)effRoi.X + effRoi.Width) * img.OriginalWidth), srcX + 1, img.OriginalWidth) - srcX;
            int srcH = Math.Clamp((int)Math.Ceiling(((double)effRoi.Y + effRoi.Height) * img.OriginalHeight), srcY + 1, img.OriginalHeight) - srcY;

            int pad = ScalePixels(10);
            int top = Math.Min(ScalePixels(28), pane.Height / 2);
            float availW = Math.Max(1, pane.Width - pad * 2);
            float availH = Math.Max(1, pane.Height - pad * 2 - top);
            float refCropW = Math.Max(1f, effRoi.Width * ReferenceWidth);
            float refCropH = Math.Max(1f, effRoi.Height * ReferenceHeight);
            float fitScale = Math.Min(availW / refCropW, availH / refCropH);
            float drawW = Math.Max(1f, refCropW * fitScale);
            float drawH = Math.Max(1f, refCropH * fitScale);
            float dx = pane.Left + (pane.Width - drawW) * 0.5f;
            float dy = pane.Top + top + (pane.Height - top - drawH) * 0.5f;
            var destRect = new RectangleF(dx, dy, drawW, drawH);

            float zoomX = drawW / srcW, zoomY = drawH / srcH;
            var bmp = img.SelectLevel(img.OriginalWidth * zoomX, img.OriginalHeight * zoomY);
            if (bmp != null)
            {
                float scaleX = bmp.Width / (float)img.OriginalWidth;
                float scaleY = bmp.Height / (float)img.OriginalHeight;
                var mipSrc = new RectangleF(srcX * scaleX, srcY * scaleY, srcW * scaleX, srcH * scaleY);
                DrawBitmapInPane(g, pane, bmp, destRect, mipSrc, zoomX >= 1f && zoomY >= 1f);
            }

            string hud = string.Format("{0} | [{1},{2} {3}x{4}] | {5:F0}%",
                title, srcX, srcY, srcW, srcH, zoomX * 100f);
            DrawHudBadge(g, pane, hud);
        }

        private void DrawPyramidInPane(Graphics g, Rectangle clipRect, ImagePyramid img, RectangleF destRect)
        {
            if (img == null || clipRect.Width <= 0 || clipRect.Height <= 0 || destRect.Width <= 0f || destRect.Height <= 0f)
                return;

            var bmp = img.SelectLevel(destRect.Width, destRect.Height);
            if (bmp != null)
            {
                DrawBitmapInPane(g, clipRect, bmp, destRect, new RectangleF(0, 0, bmp.Width, bmp.Height),
                    destRect.Width >= img.OriginalWidth && destRect.Height >= img.OriginalHeight);
            }
        }

        private void DrawBitmapInPane(Graphics g, Rectangle pane, Bitmap bmp, RectangleF destination, RectangleF source, bool atLeastNativeSize)
        {
            var visible = RectangleF.Intersect(destination, pane);
            if (visible.Width <= 0f || visible.Height <= 0f)
                return;

            // Map only the visible destination to the bitmap. Large zooms stay inside GDI+'s drawing coordinates.
            double scaleX = source.Width / (double)destination.Width;
            double scaleY = source.Height / (double)destination.Height;
            var crop = new RectangleF(
                (float)(source.X + ((double)visible.X - destination.X) * scaleX),
                (float)(source.Y + ((double)visible.Y - destination.Y) * scaleY),
                (float)(visible.Width * scaleX),
                (float)(visible.Height * scaleY));

            var state = g.Save();
            try
            {
                g.SetClip(pane, CombineMode.Intersect);
                g.FillRectangle(_checkerBrush, visible);
                g.InterpolationMode = _pixelPerfectZoom && atLeastNativeSize
                    ? InterpolationMode.NearestNeighbor
                    : InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode = PixelOffsetMode.Half;
                g.DrawImage(bmp, visible, crop, GraphicsUnit.Pixel);

                if (destination.Left >= pane.Left)
                    g.DrawLine(Pens.DimGray, visible.Left, visible.Top, visible.Left, visible.Bottom);
                if (destination.Right <= pane.Right)
                    g.DrawLine(Pens.DimGray, visible.Right, visible.Top, visible.Right, visible.Bottom);
                if (destination.Top >= pane.Top)
                    g.DrawLine(Pens.DimGray, visible.Left, visible.Top, visible.Right, visible.Top);
                if (destination.Bottom <= pane.Bottom)
                    g.DrawLine(Pens.DimGray, visible.Left, visible.Bottom, visible.Right, visible.Bottom);
            }
            finally
            {
                g.Restore(state);
            }
        }

        private void DrawPaneMessage(Graphics g, Rectangle pane, string text)
        {
            if (pane.Width <= 0 || pane.Height <= 0)
                return;
            using (var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
                g.DrawString(text, _hudFont, Brushes.Gray, pane, sf);
        }

        private void DrawHudBadge(Graphics g, Rectangle pane, string text, bool alignRight = false)
        {
            int margin = ScalePixels(8), padX = ScalePixels(5), padY = ScalePixels(3);
            int availableWidth = pane.Width - margin * 2;
            if (availableWidth <= padX * 2 || string.IsNullOrEmpty(text))
                return;
            var size = TextRenderer.MeasureText(g, text, _hudFont, new Size(int.MaxValue, int.MaxValue), HudTextFlags);
            if (pane.Height < margin + size.Height + padY * 2)
                return;
            int width = Math.Min(availableWidth, size.Width + padX * 2);
            int x = alignRight ? pane.Right - margin - width : pane.Left + margin;
            var box = new Rectangle(x, pane.Top + margin, width, size.Height + padY * 2);
            g.FillRectangle(_hudBgBrush, box);
            g.DrawRectangle(Pens.DimGray, box);
            box.Inflate(-padX, -padY);
            TextRenderer.DrawText(g, text, _hudFont, box, Color.WhiteSmoke, HudTextFlags);
        }

        private string GetResultDisplayTitle()
        {
            var item = ActiveResultItem;
            if (item == null)
                return "结果";
            if (!string.IsNullOrWhiteSpace(item.Label))
                return item.Label;
            if (!string.IsNullOrWhiteSpace(item.Engine))
                return item.Engine;
            return "结果";
        }

        private string FormatHud(string prefix, ImagePyramid img, double zoom, bool isResult)
        {
            if (img == null)
                return prefix + " | 无";
            string sizeStr = FormatBytes(img.FileSizeBytes);
            double effectiveScale = zoom;
            if (!isResult && ReferenceWidth > 0 && img.OriginalWidth > 0)
            {
                effectiveScale = (ReferenceWidth * zoom) / img.OriginalWidth;
            }
            string ratioNote = "";
            if (isResult && _original != null && _original.OriginalWidth > 0)
            {
                double ups = (double)img.OriginalWidth / _original.OriginalWidth;
                ratioNote = string.Format(" ({0:0.##}x)", ups);
            }
            return string.Format("{0} | {1}x{2}{3} | {4} | {5:F0}%",
                prefix, img.OriginalWidth, img.OriginalHeight, ratioNote, sizeStr, effectiveScale * 100.0);
        }

        public static string FormatBytes(long bytes)
        {
            if (bytes < 1024) return bytes + " B";
            if (bytes < 1024 * 1024) return string.Format("{0:F1} KB", bytes / 1024.0);
            return string.Format("{0:F2} MB", bytes / (1024.0 * 1024.0));
        }

        private RectangleF[] GetRoiHandleRects(RectangleF roiScreen)
        {
            float hs = ScalePixels(4);
            float mx = roiScreen.Left + roiScreen.Width * 0.5f;
            float my = roiScreen.Top + roiScreen.Height * 0.5f;
            return new[]
            {
                new RectangleF(roiScreen.Left - hs, roiScreen.Top - hs, hs * 2, hs * 2),
                new RectangleF(mx - hs, roiScreen.Top - hs, hs * 2, hs * 2),
                new RectangleF(roiScreen.Right - hs, roiScreen.Top - hs, hs * 2, hs * 2),
                new RectangleF(roiScreen.Right - hs, my - hs, hs * 2, hs * 2),
                new RectangleF(roiScreen.Right - hs, roiScreen.Bottom - hs, hs * 2, hs * 2),
                new RectangleF(mx - hs, roiScreen.Bottom - hs, hs * 2, hs * 2),
                new RectangleF(roiScreen.Left - hs, roiScreen.Bottom - hs, hs * 2, hs * 2),
                new RectangleF(roiScreen.Left - hs, my - hs, hs * 2, hs * 2)
            };
        }

        private RoiHandle HitTestRoiHandle(RectangleF roiScreen, Point pt)
        {
            var rects = GetRoiHandleRects(roiScreen);
            RoiHandle[] handles =
            {
                RoiHandle.TopLeft, RoiHandle.Top, RoiHandle.TopRight, RoiHandle.Right,
                RoiHandle.BottomRight, RoiHandle.Bottom, RoiHandle.BottomLeft, RoiHandle.Left
            };
            int hitPadding = ScalePixels(3);
            for (int i = 0; i < rects.Length; i++)
            {
                var inflated = RectangleF.Inflate(rects[i], hitPadding, hitPadding);
                if (inflated.Contains(pt))
                    return handles[i];
            }
            return RoiHandle.None;
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            Focus();
            if (e.Button != MouseButtons.Left || (_original == null && GetActiveResultPyramid() == null))
                return;

            _dragStartPoint = e.Location;
            if (_overrideMode != ImageOverrideMode.None || _viewMode == CompareViewMode.SideBySide)
            {
                if (_overrideMode == ImageOverrideMode.None &&
                    !SideBySideLeftPane.Contains(e.Location) && !SideBySideRightPane.Contains(e.Location))
                    return;
                if (_overrideMode == ImageOverrideMode.None && !_syncViewports && SideBySideRightPane.Contains(e.Location))
                {
                    _dragMode = DragMode.PanRight;
                    _dragStartCenterU = _rightViewport.CenterU;
                    _dragStartCenterV = _rightViewport.CenterV;
                }
                else
                {
                    _dragMode = DragMode.PanLeft;
                    _dragStartCenterU = _leftViewport.CenterU;
                    _dragStartCenterV = _leftViewport.CenterV;
                }
                return;
            }

            if (_viewMode == CompareViewMode.SplitSlider)
            {
                int splitX = SplitX(SplitPane);
                if (Math.Abs(e.X - splitX) <= ScalePixels(12))
                {
                    _dragMode = DragMode.SplitDivider;
                }
                else
                {
                    _dragMode = DragMode.PanLeft;
                    _dragStartCenterU = _leftViewport.CenterU;
                    _dragStartCenterV = _leftViewport.CenterV;
                }
                return;
            }

            if (_viewMode == CompareViewMode.RoiZoom)
            {
                var ovPane = RoiOverviewPane;
                if (ovPane.Contains(e.Location))
                {
                    var ovImgRect = ComputeOverviewImageRect(ovPane);
                    if (ovImgRect.Width > 0 && ovImgRect.Height > 0)
                    {
                        var roiScreen = new RectangleF(
                            ovImgRect.Left + _roiNormalized.X * ovImgRect.Width,
                            ovImgRect.Top + _roiNormalized.Y * ovImgRect.Height,
                            _roiNormalized.Width * ovImgRect.Width,
                            _roiNormalized.Height * ovImgRect.Height);

                        _dragStartRoi = _roiNormalized;
                        var handle = HitTestRoiHandle(roiScreen, e.Location);
                        if (handle != RoiHandle.None)
                        {
                            _dragMode = DragMode.RoiResize;
                            _activeRoiHandle = handle;
                        }
                        else if (roiScreen.Contains(e.Location))
                        {
                            _dragMode = DragMode.RoiMove;
                        }
                        else if (ovImgRect.Contains(e.Location))
                        {
                            _dragMode = DragMode.RoiCreate;
                            _dragCreateAnchorNorm = new PointF(
                                Math.Max(0f, Math.Min(1f, (e.X - ovImgRect.Left) / ovImgRect.Width)),
                                Math.Max(0f, Math.Min(1f, (e.Y - ovImgRect.Top) / ovImgRect.Height)));
                        }
                    }
                }
                else if (RoiOriginalPane.Contains(e.Location) || RoiResultPane.Contains(e.Location))
                {
                    _dragMode = DragMode.RoiDetailPan;
                    _dragStartRoi = _roiNormalized;
                }
            }
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (_dragMode == DragMode.None)
            {
                UpdateCursorForPoint(e.Location);
                return;
            }

            int dx = e.X - _dragStartPoint.X;
            int dy = e.Y - _dragStartPoint.Y;

            if (_dragMode == DragMode.PanLeft || _dragMode == DragMode.PanRight)
            {
                var vp = _dragMode == DragMode.PanRight ? _rightViewport : _leftViewport;
                var pane = SplitPane;
                if (_overrideMode == ImageOverrideMode.None && _viewMode == CompareViewMode.SideBySide)
                    pane = SideBySideRightPane.Contains(_dragStartPoint) ? SideBySideRightPane : SideBySideLeftPane;
                var image = ComputeImageRect(pane, vp);
                if (image.Width > 0f && image.Height > 0f)
                {
                    SetVisibleCenter(vp, pane, image, _dragStartCenterU - dx / (double)image.Width,
                        _dragStartCenterV - dy / (double)image.Height);
                    Invalidate();
                    OnViewStateChanged();
                }
                return;
            }

            if (_dragMode == DragMode.SplitDivider)
            {
                var pane = SplitPane;
                if (pane.Width > 0)
                    SplitRatio = (double)(e.X - pane.Left) / pane.Width;
                return;
            }

            if (_dragMode == DragMode.RoiMove)
            {
                var ovImgRect = ComputeOverviewImageRect(RoiOverviewPane);
                if (ovImgRect.Width > 0 && ovImgRect.Height > 0)
                {
                    float du = dx / ovImgRect.Width;
                    float dv = dy / ovImgRect.Height;
                    RoiNormalized = new RectangleF(_dragStartRoi.X + du, _dragStartRoi.Y + dv, _dragStartRoi.Width, _dragStartRoi.Height);
                }
                return;
            }

            if (_dragMode == DragMode.RoiCreate)
            {
                var ovImgRect = ComputeOverviewImageRect(RoiOverviewPane);
                if (ovImgRect.Width > 0 && ovImgRect.Height > 0)
                {
                    float cu = Math.Max(0f, Math.Min(1f, (e.X - ovImgRect.Left) / ovImgRect.Width));
                    float cv = Math.Max(0f, Math.Min(1f, (e.Y - ovImgRect.Top) / ovImgRect.Height));
                    float x = Math.Min(_dragCreateAnchorNorm.X, cu);
                    float y = Math.Min(_dragCreateAnchorNorm.Y, cv);
                    float w = Math.Max(0.02f, Math.Abs(cu - _dragCreateAnchorNorm.X));
                    float h = Math.Max(0.02f, Math.Abs(cv - _dragCreateAnchorNorm.Y));
                    RoiNormalized = new RectangleF(x, y, w, h);
                }
                return;
            }

            if (_dragMode == DragMode.RoiResize)
            {
                var ovImgRect = ComputeOverviewImageRect(RoiOverviewPane);
                if (ovImgRect.Width > 0 && ovImgRect.Height > 0)
                {
                    float du = dx / ovImgRect.Width;
                    float dv = dy / ovImgRect.Height;
                    float l = _dragStartRoi.Left;
                    float t = _dragStartRoi.Top;
                    float r = _dragStartRoi.Right;
                    float b = _dragStartRoi.Bottom;
                    const float minSpan = 0.02f;

                    if (_activeRoiHandle == RoiHandle.TopLeft || _activeRoiHandle == RoiHandle.Left || _activeRoiHandle == RoiHandle.BottomLeft)
                        l = Math.Max(0f, Math.Min(r - minSpan, l + du));
                    if (_activeRoiHandle == RoiHandle.TopRight || _activeRoiHandle == RoiHandle.Right || _activeRoiHandle == RoiHandle.BottomRight)
                        r = Math.Min(1f, Math.Max(l + minSpan, r + du));
                    if (_activeRoiHandle == RoiHandle.TopLeft || _activeRoiHandle == RoiHandle.Top || _activeRoiHandle == RoiHandle.TopRight)
                        t = Math.Max(0f, Math.Min(b - minSpan, t + dv));
                    if (_activeRoiHandle == RoiHandle.BottomLeft || _activeRoiHandle == RoiHandle.Bottom || _activeRoiHandle == RoiHandle.BottomRight)
                        b = Math.Min(1f, Math.Max(t + minSpan, b + dv));

                    RoiNormalized = new RectangleF(l, t, r - l, b - t);
                }
                return;
            }

            if (_dragMode == DragMode.RoiDetailPan)
            {
                var pane = RoiOriginalPane.Contains(_dragStartPoint) ? RoiOriginalPane : RoiResultPane;
                if (pane.Width > 0 && pane.Height > 0)
                {
                    float du = -(dx / (float)pane.Width) * _dragStartRoi.Width;
                    float dv = -(dy / (float)pane.Height) * _dragStartRoi.Height;
                    RoiNormalized = new RectangleF(_dragStartRoi.X + du, _dragStartRoi.Y + dv, _dragStartRoi.Width, _dragStartRoi.Height);
                }
            }
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            _dragMode = DragMode.None;
            _activeRoiHandle = RoiHandle.None;
        }

        protected override void OnMouseCaptureChanged(EventArgs e)
        {
            base.OnMouseCaptureChanged(e);
            if (!Capture)
            {
                _dragMode = DragMode.None;
                _activeRoiHandle = RoiHandle.None;
            }
        }

        private void SetVisibleCenter(ViewportState viewport, Rectangle pane, RectangleF image, double u, double v)
        {
            int margin = ScalePixels(16);
            double minU = (Math.Min(margin, Math.Min(image.Width, pane.Width) * 0.5) - pane.Width * 0.5) / image.Width;
            double minV = (Math.Min(margin, Math.Min(image.Height, pane.Height) * 0.5) - pane.Height * 0.5) / image.Height;
            viewport.CenterU = Math.Clamp(u, minU, 1.0 - minU);
            viewport.CenterV = Math.Clamp(v, minV, 1.0 - minV);
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            base.OnMouseWheel(e);
            int refW = ReferenceWidth, refH = ReferenceHeight;
            if (e.Delta == 0 || refW <= 0 || refH <= 0)
                return;

            double factor = Math.Pow(1.15, Math.Clamp(e.Delta / 120.0, -32.0, 32.0));

            if (_viewMode == CompareViewMode.RoiZoom && _overrideMode == ImageOverrideMode.None)
            {
                if (RoiOriginalPane.Contains(e.Location) || RoiResultPane.Contains(e.Location))
                {
                    float scale = (float)(1.0 / factor);
                    float cx = _roiNormalized.X + _roiNormalized.Width * 0.5f;
                    float cy = _roiNormalized.Y + _roiNormalized.Height * 0.5f;
                    float nw = Math.Max(0.02f, Math.Min(1.0f, _roiNormalized.Width * scale));
                    float nh = Math.Max(0.02f, Math.Min(1.0f, _roiNormalized.Height * scale));
                    RoiNormalized = new RectangleF(cx - nw * 0.5f, cy - nh * 0.5f, nw, nh);
                }
                return;
            }

            Rectangle pane;
            ViewportState vp;
            if (_viewMode == CompareViewMode.SideBySide && _overrideMode == ImageOverrideMode.None)
            {
                if (SideBySideRightPane.Contains(e.Location))
                {
                    pane = SideBySideRightPane;
                    vp = _syncViewports ? _leftViewport : _rightViewport;
                }
                else if (SideBySideLeftPane.Contains(e.Location))
                {
                    pane = SideBySideLeftPane;
                    vp = _leftViewport;
                }
                else
                {
                    return;
                }
            }
            else
            {
                pane = SplitPane;
                vp = _leftViewport;
            }

            if (!pane.Contains(e.Location))
                return;
            double minZoom = Math.Min(vp.Zoom, Math.Min(0.02, GetFitZoom(pane, refW, refH)));
            double zoom = Math.Clamp(vp.Zoom * factor, minZoom, ViewportState.MaximumZoom);
            if (zoom == vp.Zoom)
                return;
            var norm = ScreenToNormalized(e.Location, pane, vp);
            vp.Zoom = zoom;
            var image = ComputeImageRect(pane, vp);
            if (image.Width > 0f && image.Height > 0f)
            {
                double cx = pane.Left + pane.Width * 0.5;
                double cy = pane.Top + pane.Height * 0.5;
                SetVisibleCenter(vp, pane, image, norm.X - (e.X - cx) / image.Width,
                    norm.Y - (e.Y - cy) / image.Height);
            }

            Invalidate();
            OnViewStateChanged();
        }

        private void UpdateCursorForPoint(Point pt)
        {
            if (_overrideMode == ImageOverrideMode.None && _viewMode == CompareViewMode.SplitSlider)
            {
                int splitX = SplitX(SplitPane);
                Cursor = Math.Abs(pt.X - splitX) <= ScalePixels(12) ? Cursors.VSplit : Cursors.SizeAll;
                return;
            }
            if (_overrideMode == ImageOverrideMode.None && _viewMode == CompareViewMode.RoiZoom && RoiOverviewPane.Contains(pt))
            {
                var ovImg = ComputeOverviewImageRect(RoiOverviewPane);
                if (ovImg.IsEmpty)
                {
                    Cursor = Cursors.Default;
                    return;
                }
                var roiScreen = new RectangleF(
                    ovImg.Left + _roiNormalized.X * ovImg.Width,
                    ovImg.Top + _roiNormalized.Y * ovImg.Height,
                    _roiNormalized.Width * ovImg.Width,
                    _roiNormalized.Height * ovImg.Height);
                if (HitTestRoiHandle(roiScreen, pt) != RoiHandle.None)
                {
                    Cursor = Cursors.SizeNWSE;
                    return;
                }
                Cursor = roiScreen.Contains(pt) ? Cursors.SizeAll : Cursors.Cross;
                return;
            }
            Cursor = Cursors.SizeAll;
        }

        protected override bool IsInputKey(Keys keyData)
        {
            if (keyData == Keys.Tab || keyData == Keys.Space)
                return true;
            return base.IsInputKey(keyData);
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (e.KeyCode == Keys.Space || e.KeyCode == Keys.Tab)
            {
                if (_overrideMode == ImageOverrideMode.None) OverrideMode = ImageOverrideMode.OriginalOnly;
                else if (_overrideMode == ImageOverrideMode.OriginalOnly) OverrideMode = ImageOverrideMode.ResultOnly;
                else OverrideMode = ImageOverrideMode.None;
                e.Handled = true;
            }
            else if (e.KeyCode == Keys.D1) { ViewMode = CompareViewMode.SideBySide; e.Handled = true; }
            else if (e.KeyCode == Keys.D2) { ViewMode = CompareViewMode.SplitSlider; e.Handled = true; }
            else if (e.KeyCode == Keys.D3) { ViewMode = CompareViewMode.RoiZoom; e.Handled = true; }
            else if (e.KeyCode == Keys.D0) { FitToWindow(); e.Handled = true; }
            else if (e.KeyCode == Keys.Oemplus || e.KeyCode == Keys.Add) { SetZoomPercent(_leftViewport.Zoom * 125.0); e.Handled = true; }
            else if (e.KeyCode == Keys.OemMinus || e.KeyCode == Keys.Subtract) { SetZoomPercent(_leftViewport.Zoom * 80.0); e.Handled = true; }
        }

        private void DisposeResultCache()
        {
            foreach (var kv in _resultCache)
            {
                kv.Value?.Dispose();
            }
            _resultCache.Clear();
        }

        private void OnViewStateChanged()
        {
            ViewStateChanged?.Invoke(this, EventArgs.Empty);
        }

        private void OnSelectedResultChanged()
        {
            SelectedResultChanged?.Invoke(this, EventArgs.Empty);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _original?.Dispose();
                _original = null;
                DisposeResultCache();
                _results.Clear();
                _activeResultIndex = -1;
                _checkerBrush?.Dispose();
                _checkerBrush = null;
                _checkerTile?.Dispose();
                _checkerTile = null;
                _hudFont?.Dispose();
                _hudFont = null;
                _emptyFont?.Dispose();
                _emptyFont = null;
                _hudBgBrush?.Dispose();
                _hudBgBrush = null;
                _dividerPen?.Dispose();
                _dividerPen = null;
                _roiPen?.Dispose();
                _roiPen = null;
                _roiShadowPen?.Dispose();
                _roiShadowPen = null;
            }
            base.Dispose(disposing);
        }
    }
}
