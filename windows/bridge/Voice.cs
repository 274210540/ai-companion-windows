using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Runtime.InteropServices;
using System.Speech.AudioFormat;
using System.Speech.Recognition;
using Map=System.Collections.Generic.Dictionary<string,object>;

internal static partial class Bridge {
    [StructLayout(LayoutKind.Sequential, Pack=2)]
    struct WaveFormat {
        public ushort tag, channels;
        public uint samples, bytes;
        public ushort align,bits,extra;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct WaveHeader {
        public IntPtr data;
        public uint length,recorded;
        public IntPtr user;
        public uint flags,loops;
        public IntPtr next,reserved;
    }
    [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr device,uint id,ref WaveFormat format,IntPtr callback,IntPtr user,int flags);
    [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr device,IntPtr header,int size);
    [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr device,IntPtr header,int size);
    [DllImport("winmm.dll")] static extern int waveInStart(IntPtr device);
    [DllImport("winmm.dll")] static extern int waveInStop(IntPtr device);
    [DllImport("winmm.dll")] static extern int waveInReset(IntPtr device);
    [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr device,IntPtr header,int size);
    [DllImport("winmm.dll")] static extern int waveInClose(IntPtr device);
    const string MicError="无法打开麦克风。请检查默认输入设备及 Windows 设置中的「隐私和安全性 · 麦克风 · 允许桌面应用访问」。仍可使用文字聊天。";
    static string ReadVoiceCommand(int milliseconds){
        var line=Task.Run(()=>Console.ReadLine());
        if(!line.Wait(milliseconds)||line.Result==null)return "";
        return Arg(Json.Deserialize<Map>(line.Result),"op");
    }
    static byte[] RecordOnce(){
        CheckInteractive();
        var fmt=new WaveFormat{tag=1,channels=1,samples=16000,bytes=32000,align=2,bits=16};
        int size=Marshal.SizeOf(typeof(WaveHeader));
        IntPtr device=IntPtr.Zero,header=Marshal.AllocHGlobal(size),data=Marshal.AllocHGlobal(32000*45);
        bool prepared=false;
        try{
            Marshal.StructureToPtr(new WaveHeader{data=data,length=32000*45},header,false);
            if(waveInOpen(out device,uint.MaxValue,ref fmt,IntPtr.Zero,IntPtr.Zero,0)!=0)throw new Denied(MicError);
            prepared=waveInPrepareHeader(device,header,size)==0;
            if(!prepared||waveInAddBuffer(device,header,size)!=0||waveInStart(device)!=0)throw new Denied(MicError);
            Send(new {recording=true});
            if(ReadVoiceCommand(45000)!="stop")throw new Denied("本次录音已取消。");
            if(waveInStop(device)!=0||waveInReset(device)!=0)throw new Denied("设备未能结束录音，已取消。");
            var buffer=(WaveHeader)Marshal.PtrToStructure(header,typeof(WaveHeader));
            if(buffer.recorded<6400||buffer.recorded>32000*45)throw new Denied("录音太短，请按住后说话。");
            var samples=new byte[buffer.recorded];
            Marshal.Copy(data,samples,0,samples.Length);
            return samples;
        }finally{
            if(device!=IntPtr.Zero){
                waveInReset(device);
                if(prepared)waveInUnprepareHeader(device,header,size);
                waveInClose(device);
            }
            Marshal.FreeHGlobal(data);Marshal.FreeHGlobal(header);
        }
    }

    static void Voice(){
        try{
            var info=SpeechRecognitionEngine.InstalledRecognizers()
                .OrderByDescending(r=>r.Culture.Name=="zh-CN").ThenByDescending(r=>r.Culture.Name==System.Globalization.CultureInfo.CurrentCulture.Name).FirstOrDefault();
            if(info==null)throw new Denied("未安装桌面语音识别器。请在 Windows 语言设置安装语音包，或使用文字输入。");
            var format=new SpeechAudioFormatInfo(16000,AudioBitsPerSample.Sixteen,AudioChannel.Mono);
            using(var engine=new SpeechRecognitionEngine(info)){
                engine.LoadGrammar(new DictationGrammar());
#if BRIDGE_TEST
                Send(new {ready=true,language=info.Culture.DisplayName,synthetic=true});
#else
                Send(new {ready=true,language=info.Culture.DisplayName});
#endif
                if(ReadVoiceCommand(65000)!="start")return;
#if BRIDGE_TEST
                Send(new {recording=true});
                if(ReadVoiceCommand(5000)!="stop")return;
                byte[] audio;
                using(var temp=new MemoryStream())
                using(var synth=new System.Speech.Synthesis.SpeechSynthesizer()){
                    var voice=synth.GetInstalledVoices(info.Culture).First();
                    synth.SelectVoice(voice.VoiceInfo.Name);
                    synth.SetOutputToAudioStream(temp,format);
                    synth.Speak(info.Culture.Name.StartsWith("zh")?"今天天气很好":"Good morning");
                    synth.SetOutputToNull();
                    temp.Write(new byte[32000],0,32000);
                    audio=temp.ToArray();
                }
#else
                byte[] audio=RecordOnce();
#endif
                using(var stream=new MemoryStream(audio,false)){
                    engine.SetInputToAudioStream(stream,format);
                    var result=new StringBuilder();
                    for(int i=0;i<60&&stream.Position<stream.Length;i++){
                        var part=engine.Recognize(TimeSpan.FromSeconds(45));
                        if(part==null)break;
                        if(result.Length!=0)result.Append(" ");
                        result.Append(part.Text);
                    }
                    if(result.Length==0)throw new Denied("没有识别到文字。请检查输入音量和语音包语言，或改用文字。");
                    Send(new {text=result.ToString()});
                }
            }
        }catch(Denied){throw;}
#if BRIDGE_TEST
        catch(Exception ex){Error(ex.ToString());}
#else
        catch(Exception){Error("本机语音识别不可用，请检查 Windows 语音包或改用文字输入。");}
#endif
    }
}
