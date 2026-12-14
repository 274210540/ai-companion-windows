using System;
using System.IO;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;
using Map=System.Collections.Generic.Dictionary<string,object>;

internal static partial class Bridge {
    [StructLayout(LayoutKind.Sequential)]
    struct JobLimits {
        public long processTime,jobTime;
        public uint limits;
        public UIntPtr minSet,maxSet;
        public uint processes;
        public UIntPtr affinity;
        public uint priority,scheduling;
        public ulong reads,writes,other,readBytes,writeBytes,otherBytes;
        public UIntPtr processMemory,jobMemory,peakProcess,peakJob;
    }
    [DllImport("kernel32.dll")] static extern IntPtr CreateJobObject(IntPtr attributes,string name);
    [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr job,int kind,ref JobLimits limits,int length);
    [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr job,IntPtr process);

    // Non-inheritable handle lives for the lifetime of this single-use bridge.
    // Terminating the bridge also ends its PowerShell and child processes.
    static void BindJob(){
        IntPtr job=CreateJobObject(IntPtr.Zero,null);
        var limits=new JobLimits{limits=0x2000};
        if(job==IntPtr.Zero || !SetInformationJobObject(job,9,ref limits,Marshal.SizeOf(typeof(JobLimits))) ||
            !AssignProcessToJobObject(job,Process.GetCurrentProcess().Handle))
            throw new Denied("无法启用进程停止保护，已取消执行。");
    }
    static string ReadOutput(StreamReader stream){
        var output=new StringBuilder();
        var data=new char[2048];
        int n;
        bool clipped=false;
        while((n=stream.Read(data,0,data.Length))>0){
            int count=Math.Min(n,8000-output.Length);
            if(count<n)clipped=true;
            output.Append(data,0,count);
        }
        if(clipped)output.Append("\n[后续输出已省略]");
        return output.ToString();
    }
    static void Terminal(Map request,bool interactive){
        CheckInteractive();
        string dir=Arg(request,"directory");
        if(!System.Text.RegularExpressions.Regex.IsMatch(dir,@"^[A-Za-z]:\\")||!Directory.Exists(dir))
            throw new Denied("请选择有效的本机起始目录。");
        string exe=Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe");
        var options=new ProcessStartInfo(exe){WorkingDirectory=dir,UseShellExecute=interactive};
        if(interactive){
            // User terminal has no model-provided arguments or connected pipes.
            options.Arguments="-NoLogo -NoProfile";
            Process.Start(options);
            Send(new{ok=true});
            return;
        }
        var command=Arg(request,"command");
        if(command.Length==0||command.Length>8192)throw new Denied("命令长度无效。");
        BindJob();
        options.CreateNoWindow=true;
        options.RedirectStandardInput=options.RedirectStandardOutput=options.RedirectStandardError=true;
        options.StandardOutputEncoding=options.StandardErrorEncoding=new UTF8Encoding(false);
        // Keep the command out of process arguments, files and command history.
        options.Arguments=@"-NoLogo -NoProfile -NonInteractive -Command ""[Console]::InputEncoding=[Console]::OutputEncoding=$OutputEncoding=[Text.UTF8Encoding]::new($false);$code=[Console]::In.ReadToEnd(); & ([ScriptBlock]::Create($code)); if(!$?){exit 1}""";
        using(var proc=Process.Start(options)){
            var stdout=Task.Run(()=>ReadOutput(proc.StandardOutput));
            var stderr=Task.Run(()=>ReadOutput(proc.StandardError));
            var bytes=Encoding.UTF8.GetBytes(command);
            using(var pipe=proc.StandardInput.BaseStream){pipe.Write(bytes,0,bytes.Length);}
            proc.WaitForExit();
            Send(new{exitCode=proc.ExitCode,output=stdout.Result,errorText=stderr.Result});
        }
    }
}
