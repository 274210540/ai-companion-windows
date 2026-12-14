using System;
using System.Drawing;
using System.Windows.Forms;
using System.Runtime.InteropServices;
using System.Diagnostics;
using System.Web.Script.Serialization;

class Fixture {
 [STAThread] static void Main(){
  Console.OutputEncoding=new System.Text.UTF8Encoding(false);
  var f=new Form{Text="Star Sample",Size=new Size(650,520),StartPosition=FormStartPosition.Manual,Location=new Point(8,8),Opacity=0.02,ShowInTaskbar=false};
  var label=new Label{Text="HELLO  WINDOW",Font=new Font("Arial",34),AutoSize=true,Top=30,Left=30};
  var field=new TextBox{Top=130,Left=30,Width=150,AccessibleName="Note"};
  var button=new Button{Text="Apply",Top=180,Left=30,Width=120};
  var panel=new Panel{AutoScroll=true,Left=230,Top=140,Height=230,Width=300};
  for(int n=0;n<40;n++)panel.Controls.Add(new Label{Text="Line "+n,Top=30*n,Left=4});
  var sensitive=new Button{Text="Protect",Top=240,Left=30,Width=120};
  button.Click+=(a,b)=>{label.Text=field.Text;};
  sensitive.Click+=(a,b)=>{field.UseSystemPasswordChar=true;};
  f.Controls.AddRange(new Control[]{label,field,button,sensitive,panel});
  f.Shown+=(a,b)=>{
    var p=Process.GetCurrentProcess();
    Console.WriteLine(new JavaScriptSerializer().Serialize(new{handle=f.Handle.ToInt64().ToString(),title=f.Text,file=p.MainModule.FileName,pid=p.Id.ToString(),started=p.StartTime.ToUniversalTime().Ticks.ToString()}));
    Console.Out.Flush();
  };
  var timer=new Timer{Interval=60000};
  timer.Tick+=(a,b)=>f.Close();
  timer.Start();
  Application.Run(f);
 }
}
