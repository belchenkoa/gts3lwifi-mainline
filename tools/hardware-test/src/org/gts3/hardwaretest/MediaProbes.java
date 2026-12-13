package org.gts3.hardwaretest;
import android.annotation.SuppressLint;
import android.content.Context;
import android.graphics.ImageFormat;
import android.hardware.camera2.*;
import android.media.*;
import android.net.Uri;
import android.os.*;
import android.util.Size;
import java.nio.ByteBuffer;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

final class MediaProbes {
    private MediaProbes() {}
    @SuppressLint("MissingPermission")
    static List<String> cameras(Context ctx) throws Exception {
        CameraManager cm=(CameraManager)ctx.getSystemService(Context.CAMERA_SERVICE);
        List<String> results=new ArrayList<>();
        for(String id:cm.getCameraIdList()) {
            HandlerThread thread=new HandlerThread("camera-"+id); thread.start();
            Handler handler=new Handler(thread.getLooper());
            AtomicBoolean closed=new AtomicBoolean(false);
            AtomicReference<CameraDevice> device=new AtomicReference<>();
            AtomicReference<CameraCaptureSession> session=new AtomicReference<>();
            AtomicReference<String> result=new AtomicReference<>("timeout");
            CountDownLatch done=new CountDownLatch(1);
            ImageReader reader=null;
            try {
                CameraCharacteristics chars=cm.getCameraCharacteristics(id);
                android.hardware.camera2.params.StreamConfigurationMap map=chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
                if(map==null) throw new IllegalStateException("No stream map");
                Size[] sizes=map.getOutputSizes(ImageFormat.YUV_420_888);
                if(sizes==null || sizes.length==0) throw new IllegalStateException("No YUV output");
                Size size=Arrays.stream(sizes).filter(s->s.getWidth()==640&&s.getHeight()==480).findFirst().orElse(sizes[0]);
                reader=ImageReader.newInstance(size.getWidth(),size.getHeight(),ImageFormat.YUV_420_888,2);
                final ImageReader target=reader;
                target.setOnImageAvailableListener(r-> {
                    if(closed.get())return;
                    try(Image image=r.acquireLatestImage()) {
                        if(image!=null && image.getPlanes()[0].getBuffer().remaining()>0) {
                            result.set("FRAME RECEIVED "+image.getWidth()+"x"+image.getHeight()+" timestamp="+image.getTimestamp());
                            done.countDown();
                        }
                    } catch(Exception e) { result.set("Image error "+e); done.countDown(); }
                },handler);
                cm.openCamera(id,new CameraDevice.StateCallback() {
                    public void onOpened(CameraDevice d) {
                        if(closed.get()) { d.close(); return; }
                        device.set(d);
                        try {
                            d.createCaptureSession(Collections.singletonList(target.getSurface()),new CameraCaptureSession.StateCallback() {
                                public void onConfigured(CameraCaptureSession s) {
                                    if(closed.get()) { s.close(); return; }
                                    session.set(s);
                                    try {
                                        CaptureRequest.Builder request=d.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                                        request.addTarget(target.getSurface());
                                        s.setRepeatingRequest(request.build(),null,handler);
                                    } catch(Exception e) { result.set("Request error "+e); done.countDown(); }
                                }
                                public void onConfigureFailed(CameraCaptureSession s) { result.set("Configure failed"); done.countDown(); }
                            },handler);
                        } catch(Exception e) { result.set("Session error "+e); done.countDown(); }
                    }
                    public void onDisconnected(CameraDevice d) { d.close(); result.set("Disconnected"); done.countDown(); }
                    public void onError(CameraDevice d,int err) { d.close(); result.set("Camera error "+err); done.countDown(); }
                },handler);
                done.await(15,TimeUnit.SECONDS);
                results.add("Camera "+id+" facing="+chars.get(CameraCharacteristics.LENS_FACING)+": "+result.get());
            } catch(Exception e) { results.add("Camera "+id+" exception: "+e); }
            finally {
                closed.set(true);
                CameraCaptureSession s=session.get(); if(s!=null)s.close();
                CameraDevice d=device.get(); if(d!=null)d.close();
                if(reader!=null)reader.close();
                thread.quitSafely(); thread.join(2000);
            }
        }
        return results;
    }
    static String decode(Context ctx,Uri uri) throws Exception {
        MediaExtractor extractor=new MediaExtractor();
        MediaCodec codec=null;
        try {
            extractor.setDataSource(ctx,uri,null);
            MediaFormat format=null;
            String mime=null;
            for(int i=0;i<extractor.getTrackCount();i++) {
                MediaFormat f=extractor.getTrackFormat(i);
                String m=f.getString(MediaFormat.KEY_MIME);
                if(m!=null&&m.startsWith("video/")) { extractor.selectTrack(i); format=f; mime=m; break; }
            }
            if(format==null)return "No video track";
            String name;
            switch(mime) {
                case "video/avc": name="c2.v4l2.avc.decoder"; break;
                case "video/hevc": name="c2.v4l2.hevc.decoder"; break;
                case "video/x-vnd.on2.vp8": name="c2.v4l2.vp8.decoder"; break;
                case "video/x-vnd.on2.vp9": name="c2.v4l2.vp9.decoder"; break;
                default: return "Unsupported hardware test MIME "+mime;
            }
            if(format.getInteger(MediaFormat.KEY_WIDTH)>1920||format.getInteger(MediaFormat.KEY_HEIGHT)>1080)
                return "Use a <=1080p test clip (no 4K stress test)";
            codec=MediaCodec.createByCodecName(name);
            codec.configure(format,null,null,0); codec.start();
            MediaCodec.BufferInfo info=new MediaCodec.BufferInfo();
            int frames=0, submitted=0;
            boolean eos=false, outputEos=false;
            long start=SystemClock.elapsedRealtime();
            while(frames<60&&!outputEos&&SystemClock.elapsedRealtime()-start<20000) {
                if(!eos) {
                    int in=codec.dequeueInputBuffer(10000);
                    if(in>=0) {
                        ByteBuffer buf=codec.getInputBuffer(in);
                        if(buf==null)throw new IllegalStateException("Missing input buffer");
                        buf.clear(); int n=extractor.readSampleData(buf,0);
                        if(n<0) { codec.queueInputBuffer(in,0,0,0,MediaCodec.BUFFER_FLAG_END_OF_STREAM); eos=true; }
                        else {
                            codec.queueInputBuffer(in,0,n,extractor.getSampleTime(),0);
                            submitted++; extractor.advance();
                        }
                    }
                }
                int out=codec.dequeueOutputBuffer(info,10000);
                if(out>=0) {
                    if(info.size>0 && (info.flags&MediaCodec.BUFFER_FLAG_CODEC_CONFIG)==0)frames++;
                    outputEos=(info.flags&MediaCodec.BUFFER_FLAG_END_OF_STREAM)!=0;
                    codec.releaseOutputBuffer(out,false);
                }
            }
            return "Decoder "+name+" "+mime+" submitted="+submitted+" output frames="+frames+
                " elapsed_ms="+(SystemClock.elapsedRealtime()-start)+" eos="+outputEos+
                (frames>=60||outputEos&&frames>0?" FRAME OUTPUT CONFIRMED":" INCOMPLETE");
        } finally {
            if(codec!=null)codec.release();
            extractor.release();
        }
    }
}
