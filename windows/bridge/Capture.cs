using System;
using System.IO;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Media.Ocr;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

internal static partial class Bridge {
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left,Top,Right,Bottom; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window,out Rect bounds);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr window,IntPtr dc,uint flags);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);

    static T Finish<T>(global::Windows.Foundation.IAsyncOperation<T> operation) {
        while(operation.Status==global::Windows.Foundation.AsyncStatus.Started)System.Threading.Thread.Sleep(10);
        return operation.GetResults();
    }
    static string Ocr(byte[] png) {
        var engine=OcrEngine.TryCreateFromUserProfileLanguages();
        if(engine==null)return "";
        using(var stream=new InMemoryRandomAccessStream()){
            using(var writer=new DataWriter(stream)){
                writer.WriteBytes(png);
                Finish<uint>(writer.StoreAsync());
                writer.DetachStream();
            }
            stream.Seek(0);
            var decoder=Finish<BitmapDecoder>(BitmapDecoder.CreateAsync(stream));
            using(var bitmap=Finish<SoftwareBitmap>(decoder.GetSoftwareBitmapAsync())){
                var result=Finish<OcrResult>(engine.RecognizeAsync(bitmap));
                return Clip(result.Text,7000);
            }
        }
    }

    static void Capture(IntPtr window) {
        Rect rect;
        if(IsIconic(window)||!GetWindowRect(window,out rect))throw new Denied("请先还原所选窗口。");
        int w=rect.Right-rect.Left,h=rect.Bottom-rect.Top;
        if(w<10||h<10||w>8192||h>8192||(long)w*h>20000000)throw new Denied("窗口尺寸超出限制。");
        using(var image=new Bitmap(w,h,PixelFormat.Format24bppRgb)){
            using(var canvas=Graphics.FromImage(image)){
                IntPtr dc=canvas.GetHdc();
                try {if(!PrintWindow(window,dc,2))throw new Denied("目标应用不允许截图。");}
                finally {canvas.ReleaseHdc(dc);}
            }
            double scale=Math.Min(1,1920.0/Math.Max(w,h));
            using(var small=new Bitmap(image,(int)(w*scale),(int)(h*scale)))
            using(var buffer=new MemoryStream()){
                small.Save(buffer,ImageFormat.Png);
                if(buffer.Length>6000000)throw new Denied("图像过大，请缩小窗口。");
                byte[] bytes=buffer.ToArray();
                string text="";
                try{text=Task.Run(()=>Ocr(bytes)).GetAwaiter().GetResult();}catch(Exception){}
                if(Restricted.IsMatch(text))throw new Denied("检测到可能包含凭据或付款信息的窗口，已丢弃截图。");
                Send(new {png=Convert.ToBase64String(bytes),text=text});
            }
        }
    }
}
