using System;
using System.IO;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Collections.Generic;
using System.Windows.Automation;
using System.Windows.Forms;
using System.Security.Cryptography;
using Map=System.Collections.Generic.Dictionary<string,object>;

internal static partial class Bridge {
    delegate bool Callback(IntPtr window,IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(Callback callback,IntPtr data);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd,StringBuilder title,int length);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out int pid);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hwnd,int cmd);
    [DllImport("user32.dll")] static extern IntPtr OpenInputDesktop(int flags,bool inherit,int rights);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr window,int attribute,out int value,int size);
    [DllImport("advapi32.dll")] static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
    [DllImport("advapi32.dll")] static extern bool GetTokenInformation(IntPtr token,int info,out int value,int length,out int returned);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

    static readonly Regex UnsafeApp=new Regex(@"^(companion|companionbridge|msedge.*|iexplore|chrome|brave|firefox|opera|vivaldi|browser|safari|tor|360se|qqbrowser|chromium|explorer|cmd|powershell.*|pwsh|conhost|windowsterminal|regedit|mmc|systemsettings|msiexec|taskmgr|credentialui.*|securityhealth.*|applicationframehost|shellexperiencehost|mstsc|control|runas|rundll32|wscript|cscript|mshta|python.*|node|javaw?|bash|wsl|code|cursor|devenv|wt|git|dotnet|electron|wezterm.*|putty|.*(install|setup|keepass|password|bitwarden|authenticator|terminal|wallet|remote|secure|vault).*)\.exe$",RegexOptions.IgnoreCase);
    static readonly Regex UnsafeControl=new Regex(@"密码|凭据|验证|令牌|转账|支付|安装|管理员|系统设置|terminal|powershell|command prompt|shell|address bar|地址栏|验证码|信用卡|银行卡|安全码|payment|credit|debit|card number|iban|bank|security.code|pin.code|authorize|oauth|认证|授权登录",RegexOptions.IgnoreCase);

    static void CheckInteractive(){
        IntPtr desktop=OpenInputDesktop(0,false,0x100);
        if(desktop==IntPtr.Zero)throw new Denied("屏幕已锁定或处于安全桌面。");
        CloseDesktop(desktop);
    }
    static bool AllowedPath(string file) {
        return Regex.IsMatch(file,@"^[A-Za-z]:\\")&&Path.GetExtension(file).Equals(".exe",StringComparison.OrdinalIgnoreCase)
            && !UnsafeApp.IsMatch(Path.GetFileName(file))&&!Restricted.IsMatch(file)
            &&!Regex.IsMatch(file,@"\\(temp|downloads|startup|systemapps|下载)\\",RegexOptions.IgnoreCase)
            &&(File.GetAttributes(file)&FileAttributes.ReparsePoint)==0;
    }
    static string Hash(string file) {
        using(var sha=SHA256.Create())
        using(var data=File.OpenRead(file)){return Convert.ToBase64String(sha.ComputeHash(data));}
    }
    static Map Identify(IntPtr window) {
        if(!IsWindowVisible(window))return null;
        int pid,cloaked;
        GetWindowThreadProcessId(window,out pid);
        if(pid<1||DwmGetWindowAttribute(window,14,out cloaked,4)!=0||cloaked!=0)return null;
        var title=new StringBuilder(512);
        if(GetWindowText(window,title,512)<1||Restricted.IsMatch(title.ToString())||UnsafeControl.IsMatch(title.ToString()))return null;
        using(var process=Process.GetProcessById(pid)){
            string file=process.MainModule.FileName;
            if(!AllowedPath(file))return null;
            IntPtr token;
            if(!OpenProcessToken(process.Handle,8,out token))return null;
            try{
                int admin,n;
                if(!GetTokenInformation(token,20,out admin,4,out n)||admin!=0)return null;
            }finally{CloseHandle(token);}
            return new Map{{"handle",window.ToInt64().ToString()},{"title",Clip(title.ToString(),140)},{"file",file},
             {"pid",pid.ToString()},{"started",process.StartTime.ToUniversalTime().Ticks.ToString()},{"active",window==GetForegroundWindow()}};
        }
    }

    static List<Map> Windows(){
        CheckInteractive();
        var list=new List<Map>();
        EnumWindows((hwnd,x)=>{
            try{var item=Identify(hwnd);if(item!=null)list.Add(item);}catch(Exception){}
            return list.Count<80;
        },IntPtr.Zero);
        return list;
    }
    static IntPtr CheckWindow(Map request){
        var hwnd=new IntPtr(long.Parse(Arg(request,"handle")));
        var actual=Identify(hwnd);
        if(actual==null)throw new Denied("窗口不受支持或包含敏感信息。");
        foreach(string key in new[]{"file","pid","started","title"})
            if(Arg(actual,key)!=Arg(request,key))throw new Denied("目标窗口已变化，请重新选择。");
        return hwnd;
    }
    class Node {
        public AutomationElement Element;
        public string id;
        public string name;
        public string type;
        public int depth;
        public List<string> actions=new List<string>();
    }
    static List<Node> Tree(IntPtr hwnd){
        var root=AutomationElement.FromHandle(hwnd);
        if(root==null)throw new Denied("此窗口没有可访问控件。");
        if(root.FindFirst(TreeScope.Subtree,new PropertyCondition(AutomationElement.IsPasswordProperty,true))!=null)
            throw new Denied("检测到密码输入框，已排除此窗口。");
        var nodes=new List<Node>();
        int visited=0;
        var walker=TreeWalker.ControlViewWalker;
        Action<AutomationElement,int> walk=null;
        walk=(element,depth)=>{
            if(++visited>600||depth>32)throw new Denied("窗口结构太复杂，请缩小操作范围。");
            var info=element.Current;
            if(info.IsOffscreen)return;
            var type=info.ControlType.ProgrammaticName.Replace("ControlType.","");
            string label=info.Name??"";
            string details=label+" "+Regex.Replace(info.AutomationId??"",@"\d+","")+" "+info.HelpText;
            if(info.IsPassword||Restricted.IsMatch(details)||UnsafeControl.IsMatch(details))
                throw new Denied("所选窗口可能包含敏感控件，请切换窗口。");
            var node=new Node{Element=element,id=string.Join(".",element.GetRuntimeId()),name=Clip(label,96),type=type,depth=depth};
            object pattern;
            if(info.IsEnabled){
                if((type=="Button"||type=="MenuItem"||type=="Hyperlink")&&label.Length>0&&element.TryGetCurrentPattern(InvokePattern.Pattern,out pattern))node.actions.Add("click");
                if((type=="TabItem"||type=="ListItem"||type=="MenuItem")&&element.TryGetCurrentPattern(SelectionItemPattern.Pattern,out pattern))node.actions.Add("select");
                if(type=="MenuItem"&&element.TryGetCurrentPattern(ExpandCollapsePattern.Pattern,out pattern))node.actions.Add("expand");
                if(type=="Edit"&&element.TryGetCurrentPattern(ValuePattern.Pattern,out pattern)&&!((ValuePattern)pattern).Current.IsReadOnly)node.actions.Add("fill");
                if(element.TryGetCurrentPattern(ScrollPattern.Pattern,out pattern)&&((ScrollPattern)pattern).Current.VerticallyScrollable){node.actions.Add("up");node.actions.Add("down");}
            }
            if(type=="Text"&&label.Length>0)node.actions.Add("copy");
            if(node.actions.Count>0||label.Length>0||depth<2)nodes.Add(node);
            for(var c=walker.GetFirstChild(element);c!=null;c=walker.GetNextSibling(c))walk(c,depth+1);
        };
        walk(root,0);
        return nodes;
    }

    static void Desktop(Map req,string op){
        CheckInteractive();
        if(op=="launch"){
            string path=Arg(req,"file");
            if(!AllowedPath(path)||Hash(path)!=Arg(req,"hash"))throw new Denied("程序已改变，请重新授权。");
            Process.Start(new ProcessStartInfo(path){UseShellExecute=false,WorkingDirectory=Path.GetDirectoryName(path)});
            Send(new{ok=true});return;
        }
        var window=CheckWindow(req);
        if(op=="grant"){
            Send(new {hash=Hash(Arg(req,"file"))});return;
        }
        if(op!="capture"&&Hash(Arg(req,"file"))!=Arg(req,"hash"))throw new Denied("应用已变化，请重新授权。");
        var nodes=Tree(window);
        CheckInteractive();
        CheckWindow(req);
        if(op=="capture"){Capture(window);return;}
        if(op=="inspect"){
            var output=new List<object>();
            foreach(var n in nodes)output.Add(new {id=n.id,name=n.name,type=n.type,depth=n.depth,actions=n.actions});
            Send(new{nodes=output});return;
        }
        string action=Arg(req,"action");
        if(action=="focus"){
            if(IsIconic(window))ShowWindow(window,9);
            if(!SetForegroundWindow(window))throw new Denied("系统没有允许切换窗口，请手动切换。");
        }else{
            var node=nodes.Find(n=>n.id==Arg(req,"id")&&n.name==Arg(req,"name")&&n.type==Arg(req,"type")&&n.actions.Contains(action));
            if(node==null)throw new Denied("控件已变化，请刷新后再试。");
            var element=node.Element;
            switch(action){
             case "click": ((InvokePattern)element.GetCurrentPattern(InvokePattern.Pattern)).Invoke();break;
             case "select": ((SelectionItemPattern)element.GetCurrentPattern(SelectionItemPattern.Pattern)).Select();break;
             case "expand": ((ExpandCollapsePattern)element.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Expand();break;
             case "up": case "down": ((ScrollPattern)element.GetCurrentPattern(ScrollPattern.Pattern)).Scroll(ScrollAmount.NoAmount,action=="up"?ScrollAmount.LargeDecrement:ScrollAmount.LargeIncrement);break;
             case "copy": Clipboard.SetText(node.name);break;
             case "fill":
                string value=Arg(req,"value");
                if(value.Length<1||value.Length>500||Regex.IsMatch(value,@"[\x00-\x1f]|[0-9]{4,}")||Restricted.IsMatch(value)||element.Current.IsPassword)
                    throw new Denied("禁止填写凭据、验证码、支付信息或多行指令。");
                ((ValuePattern)element.GetCurrentPattern(ValuePattern.Pattern)).SetValue(value);break;
             default: throw new InvalidDataException();
            }
        }
        Send(new{ok=true});
    }
}
