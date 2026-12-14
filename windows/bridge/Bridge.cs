using System;
using System.IO;
using System.Text;
using System.Windows.Forms;
using System.Web.Script.Serialization;
using System.Collections.Generic;
using System.Diagnostics;
using System.Security.Principal;
using System.Threading;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using Map = System.Collections.Generic.Dictionary<string, object>;

internal static partial class Bridge {
    static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 12 * 1024 * 1024 };
    static string Arg(Map input, string key) {
        object item;
        if(!input.TryGetValue(key,out item) || !(item is string)) throw new InvalidDataException();
        return (string)item;
    }

    static readonly Regex Restricted = new Regex(@"密码|私钥|口令|验证码|安全码|支付|付款|转账|银行卡|证件|凭据|令牌|授权登录|登录|登陆|密钥|密码库|远程桌面|管理员|password|passcode|credential|private.key|api.key|secret|one.time|sign.in|log.in|login|credit.card|payment|[0-9]{6,}|\b(pin|otp|cvc|cvv|token|passwords)\b",RegexOptions.IgnoreCase);
    static string Clip(string text,int n) {
        return text.Length>n ? text.Substring(0,n) : text;
    }
    static void Send(object message) {
        Console.WriteLine(Json.Serialize(message));
        Console.Out.Flush();
    }
    static void Error(string message) {Send(new {error=message});}
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int id);
    [STAThread]
    static void Main() {
        if(!Console.IsInputRedirected || !Console.IsOutputRedirected)return;
        // Read Dart's redirected pipe as a file handle. Console.ReadLine can stall on repeated Windows pipe writes.
        var input=new Microsoft.Win32.SafeHandles.SafeFileHandle(GetStdHandle(-10),false);
        Console.SetIn(new StreamReader(new FileStream(input,FileAccess.Read,4096,false),new UTF8Encoding(false),false,4096));
        Console.OutputEncoding=new UTF8Encoding(false);
        try {
            if(new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator)){
                Error("请以普通用户身份打开应用。");return;
            }
            SetProcessDpiAwarenessContext(new IntPtr(-4));
            var request=Json.Deserialize<Map>(Console.ReadLine());
            string op=Arg(request,"op");
            switch(op) {
                case "terminal": case "powershell": Terminal(request,op=="terminal");break;
                case "voice": Voice();break;
                case "open": Application.Run(new SiteWindow(request));break;
                case "windows": Send(new {windows=Windows()});break;
                case "grant": case "capture": case "inspect": case "uia": case "launch":
                    Desktop(request,op);break;
                default: Error("未知请求。");break;
            }
        } catch(InvalidOperationException failure) {
            Error(failure is Denied ? failure.Message : "目标已经变化或不可用，请重新选择。");
        } catch(Exception) { Error("Windows 无法完成此次操作，请检查系统权限和目标状态。"); }
    }
    sealed class Denied:InvalidOperationException {public Denied(string text):base(text){}}
}
