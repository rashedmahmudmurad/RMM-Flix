using System;
using System.IO;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;
using System.Collections.Generic;
using System.Web.Script.Serialization;

namespace RMMFlix
{
    sealed class VideoMemory
    {
        public string Url {get;set;}
        public long Time {get;set;}
        public int? Subtitle {get;set;}
        public int? Audio {get;set;}
    }
    sealed class PlayerMemory
    {
        public List<VideoMemory> Recent {get;set;}
        public int Volume {get;set;}
        public float Speed {get;set;}
        public int Width {get;set;}
        public int Height {get;set;}
        public PlayerMemory(){Recent=new List<VideoMemory>();Volume=100;Speed=1;}
        public static PlayerMemory Read(string file)
        {
            if(file!=null && File.Exists(file)){
                try{return new JavaScriptSerializer().Deserialize<PlayerMemory>(File.ReadAllText(file)) ?? new PlayerMemory();}
                catch(IOException){} catch(InvalidOperationException){} catch(ArgumentException){}
            }
            return new PlayerMemory();
        }
        public void Save(string file)
        {
            if(file==null)return;
            try{
                File.WriteAllText(file+".new",new JavaScriptSerializer().Serialize(this),new UTF8Encoding(false));
                if(File.Exists(file))File.Replace(file+".new",file,null);else File.Move(file+".new",file);
            }catch(IOException){} catch(UnauthorizedAccessException){}
        }
    }
    // Standalone x64 host: VLC's native DLLs never enter the library or launcher process.
    static class Vlc
    {
        const string Dll = "libvlc.dll";
        [DllImport("kernel32", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr LoadLibraryEx(string file, IntPtr reserved, uint flags);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr libvlc_new(int argc, IntPtr argv);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_release(IntPtr instance);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr libvlc_media_new_location(IntPtr instance, byte[] url);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_release(IntPtr media);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr libvlc_media_player_new_from_media(IntPtr media);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_release(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_set_hwnd(IntPtr player, IntPtr hwnd);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_media_player_play(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_pause(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_stop(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern long libvlc_media_player_get_time(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern long libvlc_media_player_get_length(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_set_time(IntPtr player,long ms);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_media_player_get_state(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_audio_set_volume(IntPtr player,int volume);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_audio_toggle_mute(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_media_player_set_rate(IntPtr player,float rate);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_video_set_mouse_input(IntPtr player,uint enabled);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_video_set_key_input(IntPtr player,uint enabled);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr libvlc_video_get_spu_description(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr libvlc_audio_get_track_description(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_track_description_list_release(IntPtr list);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_video_set_spu(IntPtr player,int id);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_audio_set_track(IntPtr player,int id);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_video_get_spu(IntPtr player);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_video_set_spu_delay(IntPtr player,long microseconds);
        [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] public static extern long libvlc_video_get_spu_delay(IntPtr player);
        [StructLayout(LayoutKind.Sequential)] public struct Track { public int Id; public IntPtr Name, Next; }
        public static string String(IntPtr ptr)
        {
            if (ptr==IntPtr.Zero) return "";
            int len=0; while(Marshal.ReadByte(ptr,len)!=0) len++;
            byte[] bytes=new byte[len]; Marshal.Copy(ptr,bytes,0,len); return Encoding.UTF8.GetString(bytes);
        }
    }
    sealed class PlaybackWindow : Form
    {
        readonly Panel picture=new Panel();
        readonly FlowLayoutPanel bar=new FlowLayoutPanel();
        readonly TrackBar seek=new TrackBar();
        readonly Label clock=new Label();
        readonly Timer timer=new Timer();
        readonly string location;
        readonly bool smoke;
        IntPtr engine,player;
        long resume,position,duration;
        int volume=100;
        float rate=1;
        bool dragging,full,stopping;
        bool applied;
        readonly string memoryFile;
        readonly PlayerMemory memory;
        readonly VideoMemory video;
        long lastSaved;
        Rectangle restored;
        public int Result { get; private set; }
        public PlaybackWindow(string uri,string title,long start,bool probe)
        {
            location=uri; smoke=probe;
            string data=Environment.GetEnvironmentVariable("DFX_DATA_DIR");
            memoryFile=String.IsNullOrEmpty(data) || probe ? null : Path.Combine(data,"vlc-memory.json");
            memory=PlayerMemory.Read(memoryFile);
            if(memory.Recent==null)memory.Recent=new List<VideoMemory>();
            var prior=memory.Recent.Find(delegate(VideoMemory item){return item!=null && item.Url==uri;});
            video=prior ?? new VideoMemory {Url=uri};
            memory.Recent.Remove(video);memory.Recent.Insert(0,video);
            if(memory.Recent.Count>80)memory.Recent.RemoveRange(80,memory.Recent.Count-80);
            resume=prior!=null ? video.Time : start;
            volume=Math.Max(0,Math.Min(130,memory.Volume));rate=Math.Max(.25f,Math.Min(4f,memory.Speed));
            Text=title+" — RMM Flix"; ClientSize=new Size(1024,600); MinimumSize=new Size(720,420);
            if(memory.Width>=720 && memory.Height>=420)Size=new Size(Math.Min(Screen.PrimaryScreen.WorkingArea.Width,memory.Width),Math.Min(Screen.PrimaryScreen.WorkingArea.Height,memory.Height));
            BackColor=Color.Black; ForeColor=Color.White; KeyPreview=true; StartPosition=FormStartPosition.CenterScreen;
            picture.Dock=DockStyle.Fill; picture.DoubleClick+=delegate { Fullscreen(); };
            bar.Dock=DockStyle.Bottom; bar.Height=45; bar.BackColor=Color.FromArgb(40,40,40); bar.WrapContents=false;
            Controls.Add(picture); Controls.Add(bar);
            Button("‹ Library",Close); Button("Play / Pause",delegate {Vlc.libvlc_media_player_pause(player);});
            seek.Width=200; seek.Maximum=1000; seek.TickStyle=TickStyle.None;
            seek.MouseDown+=delegate {dragging=true;}; seek.MouseUp+=delegate {dragging=false; Seek(duration*seek.Value/1000);};
            bar.Controls.Add(seek); clock.AutoSize=true; clock.Margin=new Padding(4,10,4,0); bar.Controls.Add(clock);
            Button("Subs",delegate {Tracks(true);}); Button("Audio",delegate {Tracks(false);});
            Button("−",delegate {Volume(-5);}); Button("+",delegate {Volume(5);}); Button("Full",Fullscreen);
            MouseWheel+=delegate(object sender, MouseEventArgs e){Volume(Math.Sign(e.Delta)*5);};
            timer.Interval=200; timer.Tick+=Tick;
        }
        void Button(string label,Action action)
        {
            var b=new Button {Text=label,AutoSize=true,AutoSizeMode=AutoSizeMode.GrowAndShrink,FlatStyle=FlatStyle.Flat,TabStop=false};
            b.Click+=delegate {action();}; bar.Controls.Add(b);
        }
        void Fullscreen()
        {
            if(!full){restored=Bounds; FormBorderStyle=FormBorderStyle.None;Bounds=Screen.FromControl(this).Bounds;}
            else {FormBorderStyle=FormBorderStyle.Sizable;Bounds=restored;} full=!full;
        }
        void Tracks(bool subtitles)
        {
            IntPtr head=subtitles?Vlc.libvlc_video_get_spu_description(player):Vlc.libvlc_audio_get_track_description(player);
            var menu=new ContextMenuStrip(); menu.Closed+=delegate {menu.Dispose();};
            try {for(IntPtr p=head;p!=IntPtr.Zero;){
                var t=(Vlc.Track)Marshal.PtrToStructure(p,typeof(Vlc.Track)); int id=t.Id;
                menu.Items.Add(Vlc.String(t.Name),null,delegate {
                    if(subtitles){if(Vlc.libvlc_video_set_spu(player,id)==0)video.Subtitle=id;}
                    else if(Vlc.libvlc_audio_set_track(player,id)==0)video.Audio=id;
                });
                p=t.Next;
            }} finally {if(head!=IntPtr.Zero)Vlc.libvlc_track_description_list_release(head);}
            if(menu.Items.Count==0)menu.Items.Add("No tracks").Enabled=false;
            menu.Show(Cursor.Position);
        }
        void Volume(int delta){volume=Math.Max(0,Math.Min(130,volume+delta));Vlc.libvlc_audio_set_volume(player,volume);}
        void Seek(long ms){if(duration>0)Vlc.libvlc_media_player_set_time(player,Math.Max(0,Math.Min(duration-1,ms)));}
        protected override bool ProcessCmdKey(ref Message msg, Keys key)
        {
            if(player==IntPtr.Zero)return base.ProcessCmdKey(ref msg,key);
            switch(key){
            case Keys.Escape: case Keys.Back: Close();break;
            case Keys.Space: Vlc.libvlc_media_player_pause(player);break;
            case Keys.F: Fullscreen();break; case Keys.M: Vlc.libvlc_audio_toggle_mute(player);break;
            case Keys.Left:Seek(position-10000);break;case Keys.Right:Seek(position+10000);break;
            case Keys.Up:Volume(5);break;case Keys.Down:Volume(-5);break;
            case Keys.J:Tracks(true);break;case Keys.C:case Keys.L:Tracks(false);break;
            case Keys.Z:case Keys.X:Vlc.libvlc_video_set_spu_delay(player,Vlc.libvlc_video_get_spu_delay(player)+(key==Keys.X ? 100000 : -100000));break;
            case Keys.V:
                if(Vlc.libvlc_video_get_spu(player)>=0)Vlc.libvlc_video_set_spu(player,-1);
                else {
                    IntPtr list=Vlc.libvlc_video_get_spu_description(player);
                    try {for(IntPtr p=list;p!=IntPtr.Zero;){
                        var track=(Vlc.Track)Marshal.PtrToStructure(p,typeof(Vlc.Track));
                        if(track.Id>=0){Vlc.libvlc_video_set_spu(player,track.Id);break;}
                        p=track.Next;
                    }}finally{if(list!=IntPtr.Zero)Vlc.libvlc_track_description_list_release(list);}
                }
                break;
            case Keys.OemOpenBrackets:case Keys.OemCloseBrackets:rate=Math.Max(.25f,Math.Min(4f,rate+(key==Keys.OemCloseBrackets ? .1f : -.1f)));Vlc.libvlc_media_player_set_rate(player,rate);break;
            default:return base.ProcessCmdKey(ref msg,key);
            }return true;
        }
        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            engine=Vlc.libvlc_new(0,IntPtr.Zero);
            if(engine==IntPtr.Zero){Result=2;Close();return;}
            IntPtr media=Vlc.libvlc_media_new_location(engine,Encoding.UTF8.GetBytes(location+"\0"));
            if(media==IntPtr.Zero){Result=2;Close();return;}
            player=Vlc.libvlc_media_player_new_from_media(media);Vlc.libvlc_media_release(media);
            if(player==IntPtr.Zero){Result=2;Close();return;}
            Vlc.libvlc_media_player_set_hwnd(player,picture.Handle);
            Vlc.libvlc_video_set_mouse_input(player,0);Vlc.libvlc_video_set_key_input(player,0);
            if(Vlc.libvlc_media_player_play(player)!=0){Result=2;Close();return;}
            timer.Start();
            if(smoke)Console.Error.WriteLine("Playback started");
        }
        static string TimeText(long t){return TimeSpan.FromMilliseconds(Math.Max(0,t)).ToString(@"hh\:mm\:ss");}
        void Tick(object sender,EventArgs e)
        {
            int state=Vlc.libvlc_media_player_get_state(player);
            if(state==7){Result=2;Close();return;}
            if(state==6){position=duration;Close();return;}
            long length=Vlc.libvlc_media_player_get_length(player);
            if(length>0)duration=length;
            long current=Vlc.libvlc_media_player_get_time(player);
            if(current>=0)position=current;
            if(state==3 && !applied){
                applied=true;Vlc.libvlc_audio_set_volume(player,volume);Vlc.libvlc_media_player_set_rate(player,rate);
                if(video.Audio.HasValue)Vlc.libvlc_audio_set_track(player,video.Audio.Value);
                if(video.Subtitle.HasValue)Vlc.libvlc_video_set_spu(player,video.Subtitle.Value);
            }
            if(state==3 && duration>0 && resume>0){Seek(resume);resume=0;}
            clock.Text=TimeText(position)+" / "+TimeText(duration);
            if(!dragging && duration>0)seek.Value=(int)Math.Min(1000,Math.Max(0,1000*position/duration));
            if(smoke && position>=1500)Close();
            else if(Math.Abs(position-lastSaved)>=10000)Checkpoint();
        }
        void Checkpoint()
        {
            if(!applied || duration<=0)return;
            lastSaved=position;video.Time=position>=duration*.95 ? 0 : position;
            memory.Volume=volume;memory.Speed=rate;
            var bounds=full ? restored : Bounds;memory.Width=bounds.Width;memory.Height=bounds.Height;
            memory.Save(memoryFile);
        }
        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if(player!=IntPtr.Zero){
                e.Cancel=true;
                if(stopping)return;
                stopping=true;timer.Stop();Enabled=false;
                Checkpoint();
                if(smoke)Console.Error.WriteLine("Stopping playback");
                // The video output can send window messages while stopping. Keep the UI pumping.
                IntPtr closing=player;
                System.Threading.Tasks.Task.Factory.StartNew(delegate {
                    Vlc.libvlc_media_player_stop(closing);
                    Vlc.libvlc_media_player_release(closing);
                    BeginInvoke((Action)delegate {player=IntPtr.Zero;Close();});
                });
                return;
            }
            base.OnFormClosing(e);
        }
        protected override void OnFormClosed(FormClosedEventArgs e)
        {
            timer.Stop();timer.Dispose();
            if(engine!=IntPtr.Zero)Vlc.libvlc_release(engine);
            Console.WriteLine(new JavaScriptSerializer().Serialize(new {position=position/1000.0,duration=duration/1000.0}));
            base.OnFormClosed(e);
        }
        [STAThread] static int Main(string[] args)
        {
            if(args.Length<3)return 2;
            string dir=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"VideoLAN","VLC");
            if(Vlc.LoadLibraryEx(Path.Combine(dir,"libvlc.dll"),IntPtr.Zero,0x1100)==IntPtr.Zero)return 3;
            Environment.SetEnvironmentVariable("VLC_PLUGIN_PATH",Path.Combine(dir,"plugins"));
            Uri uri;long start;
            if(!Uri.TryCreate(args[0],UriKind.Absolute,out uri)||!Int64.TryParse(args[2],out start))return 2;
            if(uri.IsFile){if(uri.IsUnc || !File.Exists(uri.LocalPath))return 2;}
            else if(uri.Scheme!="http" || !System.Text.RegularExpressions.Regex.IsMatch(uri.Host,@"^172\.16\.50\.(4|7|10|12|14)$") || uri.UserInfo.Length!=0)return 2;
            Application.EnableVisualStyles();
            using(var form=new PlaybackWindow(uri.AbsoluteUri,args[1],start*1000,args.Length==4 && args[3]=="--smoke")){
                Application.Run(form);return form.Result;
            }
        }
    }
}
