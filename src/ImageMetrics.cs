using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

namespace ImageUpscaleKit.Metrics
{
    public sealed class ImageMetricResult
    {
        public double PsnrRgb { get; set; }
        public double PsnrY { get; set; }
        public double SsimY { get; set; }
        public int RefWidth { get; set; }
        public int RefHeight { get; set; }
        public int TestWidth { get; set; }
        public int TestHeight { get; set; }
        public bool ExactSizeMatch { get; set; }
        public string AlignmentPolicy { get; set; }
        public string ColorSpace { get; set; }
    }

    public static class ImageMetricsCalculator
    {
        private const int Radius = 5;
        private const int WindowSize = 2 * Radius + 1;
        private static readonly double[] Kernel = BuildGaussianKernel1D(Radius, 1.5);

        private struct Moments
        {
            public double RefMean, TestMean, RefSquare, TestSquare, Product;

            public void AddWeighted(Moments sample, double weight)
            {
                RefMean += sample.RefMean * weight;
                TestMean += sample.TestMean * weight;
                RefSquare += sample.RefSquare * weight;
                TestSquare += sample.TestSquare * weight;
                Product += sample.Product * weight;
            }

            public double Similarity()
            {
                const double c1 = 6.5025;  // (0.01 * 255)^2
                const double c2 = 58.5225; // (0.03 * 255)^2
                double refMeanSquare = RefMean * RefMean;
                double testMeanSquare = TestMean * TestMean;
                double meanProduct = RefMean * TestMean;
                double refVariance = Math.Max(0.0, RefSquare - refMeanSquare);
                double testVariance = Math.Max(0.0, TestSquare - testMeanSquare);
                double covariance = Product - meanProduct;
                return ((2.0 * meanProduct + c1) * (2.0 * covariance + c2)) /
                       ((refMeanSquare + testMeanSquare + c1) * (refVariance + testVariance + c2));
            }
        }

        private static Bitmap LoadArgbLockFree(string path)
        {
            if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
                throw new FileNotFoundException("Image file not found.", path);

            try
            {
                using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
                using (var src = Image.FromStream(stream, false, true))
                    return CopyArgb(src, src.Width, src.Height, false);
            }
            catch (ArgumentException ex)
            {
                throw new InvalidDataException("Cannot decode or convert image for metrics: " + path, ex);
            }
        }

        private static Bitmap CopyArgb(Image src, int targetW, int targetH, bool resize)
        {
            if (targetW <= 0 || targetH <= 0 || (long)targetW * targetH > int.MaxValue / 4)
                throw new InvalidDataException($"Unsupported 32-bit image dimensions for metrics: {targetW}x{targetH}.");

            var dst = new Bitmap(targetW, targetH, PixelFormat.Format32bppArgb);
            try
            {
                dst.SetResolution(96f, 96f);
                using (var g = Graphics.FromImage(dst))
                {
                    g.CompositingMode = CompositingMode.SourceCopy;
                    if (resize)
                    {
                        g.CompositingQuality = CompositingQuality.HighQuality;
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                        g.DrawImage(src, new Rectangle(0, 0, targetW, targetH));
                    }
                    else
                    {
                        g.InterpolationMode = InterpolationMode.NearestNeighbor;
                        g.DrawImage(src, new Rectangle(0, 0, targetW, targetH), 0, 0, src.Width, src.Height, GraphicsUnit.Pixel);
                    }
                }
                return dst;
            }
            catch
            {
                dst.Dispose();
                throw;
            }
        }

        private static void ReadRow(BitmapData data, int row, byte[] buffer)
        {
            if (Math.Abs((long)data.Stride) < buffer.Length)
                throw new InvalidDataException("Bitmap stride is smaller than the pixel row.");
            int offset = checked((int)((long)row * data.Stride));
            Marshal.Copy(IntPtr.Add(data.Scan0, offset), buffer, 0, buffer.Length);
        }

        private static double[] BuildGaussianKernel1D(int radius, double sigma)
        {
            int size = radius * 2 + 1;
            double[] k = new double[size];
            double sum = 0.0;
            double denom = 2.0 * sigma * sigma;
            for (int i = -radius; i <= radius; i++)
            {
                double v = Math.Exp(-(i * i) / denom);
                k[i + radius] = v;
                sum += v;
            }
            for (int i = 0; i < size; i++)
                k[i] /= sum;
            return k;
        }

        private static double Psnr(double mse)
        {
            return mse == 0.0 ? double.PositiveInfinity : 10.0 * (Math.Log10(255.0 * 255.0) - Math.Log10(mse));
        }

        public static ImageMetricResult CompareFiles(string referencePath, string testPath)
        {
            using (var refBmp = LoadArgbLockFree(referencePath))
            using (var rawTestBmp = LoadArgbLockFree(testPath))
            {
                int refW = refBmp.Width;
                int refH = refBmp.Height;
                int testW = rawTestBmp.Width;
                int testH = rawTestBmp.Height;
                bool exact = (refW == testW && refH == testH);

                using (var resized = exact ? null : CopyArgb(rawTestBmp, refW, refH, true))
                {
                    var result = new ImageMetricResult
                    {
                        RefWidth = refW,
                        RefHeight = refH,
                        TestWidth = testW,
                        TestHeight = testH,
                        ExactSizeMatch = exact,
                        AlignmentPolicy = exact ? "exact" : "bicubic_aligned_to_hr",
                        ColorSpace = "sRGB_BT601_Y"
                    };
                    Measure(refBmp, resized ?? rawTestBmp, result);
                    return result;
                }
            }
        }

        private static void Measure(Bitmap reference, Bitmap test, ImageMetricResult result)
        {
            var rect = new Rectangle(0, 0, reference.Width, reference.Height);
            var refData = reference.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try
            {
                var testData = test.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                try
                {
                    MeasureRows(refData, testData, rect.Width, rect.Height, result);
                }
                finally
                {
                    test.UnlockBits(testData);
                }
            }
            finally
            {
                reference.UnlockBits(refData);
            }
        }

        private static void MeasureRows(BitmapData reference, BitmapData test, int width, int height, ImageMetricResult result)
        {
            int rowBytes = checked(width * 4);
            var refRow = new byte[rowBytes];
            var testRow = new byte[rowBytes];
            var raw = new Moments[width];
            // Reuse the last 11 horizontally filtered rows for the vertical Gaussian pass.
            var filtered = new Moments[Math.Min(WindowSize, height)][];
            for (int i = 0; i < filtered.Length; i++)
                filtered[i] = new Moments[width];
            var window = new Moments[WindowSize][];
            int xStart = width > 12 ? Radius : 0;
            int xEnd = width > 12 ? width - Radius : width;
            int yStart = height > 12 ? Radius : 0;
            int yEnd = height > 12 ? height - Radius : height;
            double sumSqRgb = 0.0, sumSqY = 0.0, ssimSum = 0.0;
            int nextRow = 0;

            for (int y = yStart; y < yEnd; y++)
            {
                int lastRow = Math.Min(height - 1, y + Radius);
                while (nextRow <= lastRow)
                {
                    ReadRow(reference, nextRow, refRow);
                    ReadRow(test, nextRow, testRow);
                    for (int x = 0; x < width; x++)
                    {
                        int offset = x * 4;
                        int db = refRow[offset] - testRow[offset];
                        int dg = refRow[offset + 1] - testRow[offset + 1];
                        int dr = refRow[offset + 2] - testRow[offset + 2];
                        sumSqRgb += db * db + dg * dg + dr * dr;

                        double l1 = 0.299 * refRow[offset + 2] + 0.587 * refRow[offset + 1] + 0.114 * refRow[offset];
                        double l2 = 0.299 * testRow[offset + 2] + 0.587 * testRow[offset + 1] + 0.114 * testRow[offset];
                        double delta = l1 - l2;
                        sumSqY += delta * delta;
                        raw[x] = new Moments { RefMean = l1, TestMean = l2, RefSquare = l1 * l1, TestSquare = l2 * l2, Product = l1 * l2 };
                    }

                    var row = filtered[nextRow % filtered.Length];
                    for (int x = xStart; x < xEnd; x++)
                    {
                        var sum = new Moments();
                        for (int i = 0; i < WindowSize; i++)
                            sum.AddWeighted(raw[Math.Max(0, Math.Min(width - 1, x + i - Radius))], Kernel[i]);
                        row[x] = sum;
                    }
                    nextRow++;
                }

                for (int i = 0; i < WindowSize; i++)
                    window[i] = filtered[Math.Max(0, Math.Min(height - 1, y + i - Radius)) % filtered.Length];
                for (int x = xStart; x < xEnd; x++)
                {
                    var sum = new Moments();
                    for (int i = 0; i < WindowSize; i++)
                        sum.AddWeighted(window[i][x], Kernel[i]);
                    ssimSum += sum.Similarity();
                }
            }

            long pixels = (long)width * height;
            long ssimCount = (long)(xEnd - xStart) * (yEnd - yStart);
            result.PsnrRgb = Psnr(sumSqRgb / (3.0 * pixels));
            result.PsnrY = Psnr(sumSqY / pixels);
            result.SsimY = sumSqY == 0.0 ? 1.0 : Math.Clamp(ssimSum / ssimCount, -1.0, 1.0);
        }
    }
}
