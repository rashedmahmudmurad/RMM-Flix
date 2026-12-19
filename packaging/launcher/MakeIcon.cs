// Generates the application icon at build time (purple rounded square with a white "O").
// Writes a multi-size .ico: 16-128 px as 32-bit DIB entries, 256 px as PNG.
// Usage: makeicon.exe <out.ico>
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.IO;

static class MakeIcon
{
    static Bitmap Draw(int s)
    {
        var bmp = new Bitmap(s, s, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            g.Clear(Color.Transparent);
            float m = Math.Max(0.5f, s * 0.03f), r = s * 0.22f, d = r * 2;
            var rc = new RectangleF(m, m, s - 2 * m, s - 2 * m);
            using (var path = new GraphicsPath())
            {
                path.AddArc(rc.X, rc.Y, d, d, 180, 90);
                path.AddArc(rc.Right - d, rc.Y, d, d, 270, 90);
                path.AddArc(rc.Right - d, rc.Bottom - d, d, d, 0, 90);
                path.AddArc(rc.X, rc.Bottom - d, d, d, 90, 90);
                path.CloseFigure();
                using (var br = new LinearGradientBrush(rc, Color.FromArgb(255, 142, 108, 232), Color.FromArgb(255, 84, 52, 176), 60f))
                    g.FillPath(br, path);
            }
            using (var f = new Font("Segoe UI", s * 0.60f, FontStyle.Bold, GraphicsUnit.Pixel))
            using (var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
                g.DrawString("O", f, Brushes.White, new RectangleF(0, s * 0.02f, s, s), sf);
        }
        return bmp;
    }

    static byte[] Dib(Bitmap b)
    {
        int w = b.Width, h = b.Height, maskRow = ((w + 31) / 32) * 4;
        var ms = new MemoryStream();
        var bw = new BinaryWriter(ms);
        bw.Write(40); bw.Write(w); bw.Write(h * 2); bw.Write((short)1); bw.Write((short)32);
        bw.Write(0); bw.Write(w * h * 4 + maskRow * h); bw.Write(0); bw.Write(0); bw.Write(0); bw.Write(0);
        for (int y = h - 1; y >= 0; y--)
            for (int x = 0; x < w; x++)
            {
                Color c = b.GetPixel(x, y);
                bw.Write(c.B); bw.Write(c.G); bw.Write(c.R); bw.Write(c.A);
            }
        bw.Write(new byte[maskRow * h]);
        bw.Flush();
        return ms.ToArray();
    }

    static int Main(string[] args)
    {
        if (args.Length < 1) { Console.Error.WriteLine("usage: makeicon <out.ico>"); return 2; }
        int[] sizes = { 16, 20, 24, 32, 40, 48, 64, 128, 256 };
        var data = new List<byte[]>();
        foreach (int s in sizes)
            using (var b = Draw(s))
            {
                if (s == 256) { var ms = new MemoryStream(); b.Save(ms, ImageFormat.Png); data.Add(ms.ToArray()); }
                else data.Add(Dib(b));
            }
        using (var fs = File.Create(args[0]))
        using (var bw = new BinaryWriter(fs))
        {
            bw.Write((short)0); bw.Write((short)1); bw.Write((short)sizes.Length);
            int off = 6 + 16 * sizes.Length;
            for (int i = 0; i < sizes.Length; i++)
            {
                int s = sizes[i];
                bw.Write((byte)(s >= 256 ? 0 : s)); bw.Write((byte)(s >= 256 ? 0 : s));
                bw.Write((byte)0); bw.Write((byte)0); bw.Write((short)1); bw.Write((short)32);
                bw.Write(data[i].Length); bw.Write(off);
                off += data[i].Length;
            }
            foreach (var d in data) bw.Write(d);
        }
        return 0;
    }
}
