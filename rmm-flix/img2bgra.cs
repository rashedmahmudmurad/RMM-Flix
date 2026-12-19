using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

class Img2Bgra {
    static int Main(string[] args) {
        if (args.Length < 4) return 2;
        string inputPath = args[0];
        string outputPath = args[1];
        int targetW = int.Parse(args[2]);
        int targetH = int.Parse(args[3]);
        string mode = args.Length >= 5 ? args[4] : "contain";

        using (var src = new Bitmap(inputPath)) {
            int origW = src.Width;
            int origH = src.Height;
            if (origW <= 0 || origH <= 0) return 3;

            using (var dst = new Bitmap(targetW, targetH, PixelFormat.Format32bppArgb)) {
                using (var g = Graphics.FromImage(dst)) {
                    g.Clear(Color.FromArgb(255, 24, 20, 26));
                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.SmoothingMode = SmoothingMode.HighQuality;
                    g.PixelOffsetMode = PixelOffsetMode.HighQuality;

                    double scaleX = (double)targetW / origW;
                    double scaleY = (double)targetH / origH;
                    double scale = (mode == "cover") ? Math.Max(scaleX, scaleY) : Math.Min(scaleX, scaleY);

                    int drawW = Math.Max(1, (int)Math.Round(origW * scale));
                    int drawH = Math.Max(1, (int)Math.Round(origH * scale));
                    int drawX = (targetW - drawW) / 2;
                    int drawY = (targetH - drawH) / 2;

                    g.DrawImage(src, new Rectangle(drawX, drawY, drawW, drawH), new Rectangle(0, 0, origW, origH), GraphicsUnit.Pixel);
                }

                var rect = new Rectangle(0, 0, targetW, targetH);
                var data = dst.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                try {
                    int stride = targetW * 4;
                    byte[] buf = new byte[stride * targetH];
                    if (data.Stride == stride) {
                        Marshal.Copy(data.Scan0, buf, 0, buf.Length);
                    } else {
                        for (int y = 0; y < targetH; y++) {
                            Marshal.Copy(IntPtr.Add(data.Scan0, y * data.Stride), buf, y * stride, stride);
                        }
                    }
                    File.WriteAllBytes(outputPath, buf);
                } finally {
                    dst.UnlockBits(data);
                }
            }
            Console.WriteLine(origW + "x" + origH);
        }
        return 0;
    }
}
