package org.gts3.hardwaretest;

import android.Manifest;
import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.media.*;
import android.hardware.Sensor;
import android.hardware.SensorManager;
import android.hardware.camera2.CameraManager;
import android.os.*;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

public class MainActivity extends Activity {
    private TextView status;
    private LinearLayout root;
    private final StringBuilder report = new StringBuilder();
    private AudioTrack tone;
    private MediaRecorder recorder;
    private MediaPlayer player;
    private File recording;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private int generation;
    private final Runnable finishTone = () -> stopTone();
    private final Runnable finishRecording = () -> endRecording();

    @Override public void onCreate(Bundle b) {
        super.onCreate(b);
        ScrollView scroll = new ScrollView(this);
        root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        int p = (int)(16 * getResources().getDisplayMetrics().density);
        root.setPadding(p,p,p,p);
        scroll.addView(root);
        setContentView(scroll);
        TextView title = new TextView(this);
        title.setText("GTS3 Hardware Test");
        title.setTextSize(25);
        root.addView(title);
        status = new TextView(this);
        status.setText("Start with low media volume. Tests use the current Android audio route.");
        root.addView(status);
        button("Audio: left channel", () -> playTone(0));
        button("Audio: right channel", () -> playTone(1));
        button("Audio: stereo melody / Bluetooth / wired", () -> playTone(2));
        button("Stop playback", this::stopAudio);
        button("Microphone: record 5 seconds", this::record);
        button("Microphone: stop recording", this::endRecording);
        button("Microphone: play recording", this::playRecording);
        button("Vibration: 200 ms", this::vibrate);
        button("List audio routes, cameras, sensors, codecs", this::inventory);
        button("Test front and rear camera frames", this::testCameras);
        button("Test hardware decoder with local video", this::selectVideo);
        TextView pen = new TextView(this);
        pen.setText("Touch / S Pen test area");
        pen.setTextColor(Color.WHITE);
        pen.setBackgroundColor(Color.DKGRAY);
        pen.setMinHeight(p*6);
        pen.setOnTouchListener((v,e) -> {
            int idx=e.getActionIndex();
            pen.setText(String.format(Locale.US,"tool=%d pointers=%d x=%.1f y=%.1f pressure=%.3f buttons=%d",
                e.getToolType(idx),e.getPointerCount(),e.getX(idx),e.getY(idx),e.getPressure(idx),e.getButtonState()));
            if(e.getActionMasked()==MotionEvent.ACTION_UP) note(pen.getText().toString());
            return true;
        });
        pen.setOnHoverListener((v,e) -> {
            pen.setText(String.format(Locale.US,"hover tool=%d x=%.1f y=%.1f",e.getToolType(0),e.getX(),e.getY()));
            return true;
        });
        root.addView(pen);
        button("Mark last test PASS", () -> note("USER PASS"));
        button("Mark last test FAIL", () -> note("USER FAIL"));
        button("Export report (choose location)", () -> {
            Intent i=new Intent(Intent.ACTION_CREATE_DOCUMENT);
            i.setType("text/plain");
            i.addCategory(Intent.CATEGORY_OPENABLE);
            i.putExtra(Intent.EXTRA_TITLE,"GTS3-HardwareTest.txt");
            startActivityForResult(i,41);
        });
        note("Build: "+Build.FINGERPRINT);
    }
    private void button(String text,Runnable run) {
        Button b=new Button(this);
        b.setText(text); b.setAllCaps(false);
        b.setOnClickListener(v -> { try { run.run(); } catch(Exception e) { note("ERROR: "+e); } });
        root.addView(b);
    }
    private void note(String s) {
        report.append(System.currentTimeMillis()).append(" ").append(s).append('\n');
        status.setText(s);
    }
    private void stopTone() {
        generation++;
        handler.removeCallbacks(finishTone);
        if(tone!=null) {
            try { tone.stop(); } catch(IllegalStateException ignored) {}
            tone.release(); tone=null;
        }
    }
    private void stopAudio() {
        stopTone();
        if(player!=null) { player.release(); player=null; }
    }
    private void playTone(int channel) {
        stopAudio();
        if(recorder!=null) endRecording();
        final int rate=48000, frames=rate*3;
        short[] pcm=new short[frames*2];
        double[] notes={440,554.365,659.255,880,659.255,554.365};
        for(int i=0;i<frames;i++) {
            double f=channel==2?notes[i/(rate/2)]:440;
            double env=Math.min(1.0,Math.min(i,frames-1-i)/(rate*0.03));
            if(channel==2) { int k=i%(rate/2); env*=Math.min(1.0,Math.min(k,rate/2-1-k)/(rate*0.02)); }
            short sample=(short)(32767*0.08*env*Math.sin(2*Math.PI*f*i/rate));
            pcm[i*2]=channel==1?0:sample;
            pcm[i*2+1]=channel==0?0:sample;
        }
        tone=new AudioTrack.Builder().setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setAudioFormat(new AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
            .setTransferMode(AudioTrack.MODE_STATIC).setBufferSizeInBytes(pcm.length*2).build();
        int n=tone.write(pcm,0,pcm.length);
        if(n!=pcm.length) { stopTone(); throw new IllegalStateException("PCM write "+n); }
        tone.play();
        final int g=generation;
        note("Tone started: channel="+channel+", PCM "+rate+" Hz; user must confirm sound");
        handler.postDelayed(() -> { if(tone!=null && g==generation) note("Tone actual route: "+describe(tone.getRoutedDevice())); },600);
        handler.postDelayed(finishTone,3500);
    }
    private String describe(AudioDeviceInfo d) {
        return d==null?"not available":"type="+d.getType()+" id="+d.getId()+" name="+d.getProductName();
    }
    private void record() {
        if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},10); return;
        }
        stopAudio();
        if(recorder!=null) endRecording();
        recording=new File(getCacheDir(),"mic.m4a");
        recorder=new MediaRecorder();
        try {
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC);
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4);
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC);
            recorder.setOutputFile(recording.getAbsolutePath());
            recorder.prepare(); recorder.start();
            note("Recording; speak for five seconds");
            handler.postDelayed(finishRecording,5000);
        } catch(Exception e) { recorder.release(); recorder=null; recording.delete(); note("Record failed: "+e); }
    }
    private void endRecording() {
        handler.removeCallbacks(finishRecording);
        if(recorder==null)return;
        try { recorder.stop(); note("Recording saved: "+recording.length()+" bytes; listen to verify"); }
        catch(RuntimeException e) { recording.delete(); note("Recording failed: "+e); }
        finally { recorder.release(); recorder=null; }
    }
    private void playRecording() {
        if(recorder!=null) endRecording();
        stopAudio();
        if(recording==null || !recording.isFile()) { note("No recording"); return; }
        try {
            player=new MediaPlayer();
            player.setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build());
            player.setDataSource(recording.getAbsolutePath()); player.prepare(); player.start();
            note("Playing microphone recording");
        } catch(IOException e) { stopAudio(); note("Playback failed: "+e); }
    }
    private void vibrate() {
        Vibrator v=(Vibrator)getSystemService(Context.VIBRATOR_SERVICE);
        if(v==null || !v.hasVibrator()) { note("No vibrator reported by Android"); return; }
        v.vibrate(VibrationEffect.createOneShot(200,VibrationEffect.DEFAULT_AMPLITUDE));
        note("Vibration requested; confirm physically");
    }
    private void inventory() {
        AudioManager a=(AudioManager)getSystemService(AUDIO_SERVICE);
        for(AudioDeviceInfo d:a.getDevices(AudioManager.GET_DEVICES_ALL)) note("Audio "+describe(d)+" source="+d.isSource()+" sink="+d.isSink());
        SensorManager sm=(SensorManager)getSystemService(SENSOR_SERVICE);
        for(Sensor s:sm.getSensorList(Sensor.TYPE_ALL)) note("Sensor "+s.getType()+" "+s.getName());
        try {
            CameraManager cm=(CameraManager)getSystemService(CAMERA_SERVICE);
            for(String id:cm.getCameraIdList()) note("Camera enumerated: "+id);
        } catch(Exception e) { note("Camera enumeration: "+e); }
        for(MediaCodecInfo ci:new MediaCodecList(MediaCodecList.ALL_CODECS).getCodecInfos()) {
            for(String type:ci.getSupportedTypes()) if(type.startsWith("video/")) note("Codec "+ci.getName()+" "+type+" encoder="+ci.isEncoder()+(Build.VERSION.SDK_INT>=29?" hardware="+ci.isHardwareAccelerated():""));
        }
        note("Inventory complete; enumeration is not a functional test.");
    }
    private boolean mediaProbeBusy;
    private void testCameras() {
        if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.CAMERA},11); return;
        }
        if(mediaProbeBusy) { note("Media test already active"); return; }
        mediaProbeBusy=true;
        note("Camera test: attempting actual YUV frames, no images saved");
        new Thread(() -> {
            try {
                for(String s:MediaProbes.cameras(this)) runOnUiThread(() -> note(s));
            } catch(Exception e) { runOnUiThread(() -> note("Camera test error: "+e)); }
            finally { runOnUiThread(() -> mediaProbeBusy=false); }
        },"gts3-camera-probe").start();
    }
    private void selectVideo() {
        if(mediaProbeBusy) { note("Media test already active"); return; }
        Intent i=new Intent(Intent.ACTION_OPEN_DOCUMENT);
        i.setType("video/*"); i.addCategory(Intent.CATEGORY_OPENABLE);
        startActivityForResult(i,42);
    }
    @Override protected void onActivityResult(int request,int result,Intent data) {
        super.onActivityResult(request,result,data);
        if(request==42 && result==RESULT_OK && data!=null && data.getData()!=null && !mediaProbeBusy) {
            final android.net.Uri uri=data.getData();
            mediaProbeBusy=true;
            note("Hardware decoder test: decoding up to 60 frames");
            new Thread(() -> {
                try { String s=MediaProbes.decode(this,uri); runOnUiThread(() -> note(s)); }
                catch(Exception e) { runOnUiThread(() -> note("Decoder error: "+e)); }
                finally { runOnUiThread(() -> mediaProbeBusy=false); }
            },"gts3-codec-probe").start();
            return;
        }
        if(request==41 && result==RESULT_OK && data!=null && data.getData()!=null) {
            try(OutputStream o=getContentResolver().openOutputStream(data.getData())) {
                if(o==null) throw new IOException("No output stream");
                o.write(report.toString().getBytes(StandardCharsets.UTF_8)); note("Report exported");
            } catch(IOException e) { note("Export failed: "+e); }
        }
    }
    @Override protected void onStop() { stopAudio(); endRecording(); super.onStop(); }
}
