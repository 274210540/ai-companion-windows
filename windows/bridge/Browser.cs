using System;
using System.IO;
using System.Drawing;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using Map=System.Collections.Generic.Dictionary<string,object>;

internal static partial class Bridge {
    sealed class SiteWindow : Form {
        readonly string origin,url,script;
        readonly WebView2 view = new WebView2 {Dock=DockStyle.Fill,AllowExternalDrop=false};
        readonly Label banner=new Label {Dock=DockStyle.Top,Height=46,Padding=new Padding(12,0,0,0),
            ForeColor=Color.LightCyan,BackColor=Color.FromArgb(11,30,57),TextAlign=ContentAlignment.MiddleLeft};
        CoreWebView2 core;
        int revision;
        bool loading;
        string pageToken;
        bool Allowed(string address) {
            Uri uri;
            return Uri.TryCreate(address,UriKind.Absolute,out uri) && uri.Scheme=="https" &&
                uri.UserInfo=="" && uri.HostNameType==UriHostNameType.Dns && !uri.IsLoopback &&
                uri.Host.Contains(".") && !uri.Host.EndsWith(".local") && uri.GetLeftPart(UriPartial.Authority)==origin;
        }
        public SiteWindow(Map request){
            origin=Arg(request,"origin");url=Arg(request,"url");
            if(!Allowed(url))throw new Denied("仅允许已授权的 HTTPS 网站。");
            using(var src=new StreamReader(typeof(Bridge).Assembly.GetManifestResourceStream("CompanionBrowser.js")))
                script=src.ReadToEnd();
            Text="AI 伴侣 · 独立浏览 · "+origin;
            Width=980; Height=720;
            banner.Text="仅限 "+origin+"    ·    登录请亲自操作，关闭窗口结束浏览";
            Controls.Add(view);Controls.Add(banner);
#if BRIDGE_TEST
            if(origin!="https://fixture.example")throw new Denied("Fixture only");
            ShowInTaskbar=false;Opacity=0.01;
#endif
            Shown+=StartSite;
        }
        async void StartSite(object sender,EventArgs args){
            try{
                var dir=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"AICompanion","WebView2");
                var env=await CoreWebView2Environment.CreateAsync(null,dir);
                var options=env.CreateCoreWebView2ControllerOptions();
                options.IsInPrivateModeEnabled=true;
                options.ProfileName="task"+Guid.NewGuid().ToString("N");
                await view.EnsureCoreWebView2Async(env,options);
                core=view.CoreWebView2;
                var settings=core.Settings;
                settings.IsPasswordAutosaveEnabled=false;
                settings.IsGeneralAutofillEnabled=false;
                settings.AreDefaultContextMenusEnabled=false;
                settings.AreDevToolsEnabled=false;
                settings.IsWebMessageEnabled=false;
                settings.AreHostObjectsAllowed=false;
                settings.AreDefaultScriptDialogsEnabled=false;
                settings.AreBrowserAcceleratorKeysEnabled=false;
                settings.IsBuiltInErrorPageEnabled=false;
                core.NavigationStarting+=(s,e)=>{
                    pageToken=null;revision++;
                    if(!Allowed(e.Uri)){
                        e.Cancel=true;banner.Text="已拦截跨站跳转    ·    "+origin;
                    }else loading=true;
                };
                core.FrameNavigationStarting+=(s,e)=>e.Cancel=true;
                core.NavigationCompleted+=(s,e)=>{loading=false;banner.Text=(e.IsSuccess?"独立浏览    ·    ":"页面未加载，请检查授权或网络    ·    ")+origin;};
                core.SourceChanged+=(s,e)=>{revision++;pageToken=null;};
                core.NewWindowRequested+=(s,e)=>e.Handled=true;
                core.PermissionRequested+=(s,e)=>{e.State=CoreWebView2PermissionState.Deny;e.SavesInProfile=false;};
                core.DownloadStarting+=(s,e)=>e.Cancel=true;
                core.LaunchingExternalUriScheme+=(s,e)=>e.Cancel=true;
                core.BasicAuthenticationRequested+=(s,e)=>e.Cancel=true;
                core.ClientCertificateRequested+=(s,e)=>{e.Cancel=true;e.Handled=true;};
#if BRIDGE_TEST
                core.SetVirtualHostNameToFolderMapping("fixture.example",Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"fixture"),CoreWebView2HostResourceAccessKind.DenyCors);
#endif
                loading=true;core.Navigate(url);
                Send(new {title=origin});
                while(!IsDisposed){
                    string line=await Task.Run(()=>Console.ReadLine());
                    if(line==null||IsDisposed)break;
                    try{CheckInteractive();await Command(Json.Deserialize<Map>(line));}
                    catch(Denied denied){Error(denied.Message);}
                    #if BRIDGE_TEST
                    catch(Exception ex){Error(ex.ToString());}
#else
                    catch(Exception){Error("页面不可用或已变化，请重新读取。");}
#endif
                }
            }catch(Exception){Error("独立浏览器初始化失败，请检查 Microsoft Edge WebView2 运行时。");}
            finally{if(!IsDisposed)Close();}
        }
        async Task Command(Map request){
            var op=Arg(request,"op");
            if(op=="back"||op=="forward"||op=="reload"){
                pageToken=null;
                if(op=="back"&&core.CanGoBack)core.GoBack();
                else if(op=="forward"&&core.CanGoForward)core.GoForward();
                else if(op=="reload")core.Reload();
                else throw new Denied("没有可用的历史页面。");
                Send(new {title=origin});return;
            }
            if(loading||!Allowed(core.Source))throw new Denied("页面尚未就绪，请等待加载后重试。");
            int version=revision;
            bool read=op=="page";
            if(!read&&(op!="webAct"||pageToken==null||Arg(request,"token")!=pageToken))throw new Denied("请先重新读取页面。");
            string token=read?Guid.NewGuid().ToString("N"):pageToken;
            pageToken=null;
            // Keep the private element references outside the page's own JavaScript world.
            var tree=Json.Deserialize<Map>(await core.CallDevToolsProtocolMethodAsync("Page.getFrameTree","{}"));
            var frame=(Map)((Map)tree["frameTree"])["frame"];
            var world=Json.Deserialize<Map>(await core.CallDevToolsProtocolMethodAsync("Page.createIsolatedWorld",
                Json.Serialize(new {frameId=Arg(frame,"id"),worldName="CompanionTask"})));
            if(loading||revision!=version||!Allowed(core.Source))throw new Denied("网页已切换，请重新读取。");
            var arg=new {origin,token,read,id=read?"":Arg(request,"id"),action=read?"":Arg(request,"action"),
                value=request.ContainsKey("value")?Arg(request,"value"):""};
            var parameters=new {contextId=world["executionContextId"],returnByValue=true,
                expression="("+script+")("+Json.Serialize(arg)+")"};
            var response=Json.Deserialize<Map>(await core.CallDevToolsProtocolMethodAsync("Runtime.evaluate",Json.Serialize(parameters)));
            #if BRIDGE_TEST
            if(response.ContainsKey("exceptionDetails"))throw new Denied(Json.Serialize(response));
#endif
            var result=(Map)((Map)response["result"])["value"];
            if(result==null||!result.ContainsKey("ok"))throw new Denied("控件不可用、敏感或已变化，请在网页中亲自操作。");
            if(read){
                if(loading||revision!=version||!Allowed(core.Source))throw new Denied("页面已更新，请重新读取。");
                pageToken=token;result["token"]=token;result["title"]=origin;
            }
            if(!read&&result.ContainsKey("navigate")){
                var address=Arg(result,"navigate");
                if(!Allowed(address)||revision!=version)throw new Denied("网页已切换或链接未授权。");
                core.Navigate(address);result.Remove("navigate");
            }
            Send(result);
        }
    }
}
