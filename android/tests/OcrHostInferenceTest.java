import ai.onnxruntime.*;
import io.github.ctrixin.polaclip.OcrPostProcess;
import java.awt.image.BufferedImage;
import java.awt.Graphics2D;
import java.awt.RenderingHints;
import javax.imageio.ImageIO;
import java.io.File;
import java.nio.FloatBuffer;
import java.nio.file.Files;
import java.util.*;

/** Run against desktop onnxruntime 1.20.0, deliberately using the Android engine's tensor convention. */
public class OcrHostInferenceTest {
    static OrtEnvironment env = OrtEnvironment.getEnvironment();
    static BufferedImage resize(BufferedImage image, int w, int h) {
        BufferedImage out = new BufferedImage(w,h,BufferedImage.TYPE_INT_RGB);
        Graphics2D g=out.createGraphics(); g.setRenderingHint(RenderingHints.KEY_INTERPOLATION,RenderingHints.VALUE_INTERPOLATION_BILINEAR);
        g.drawImage(image,0,0,w,h,null); g.dispose(); return out;
    }
    static OnnxTensor tensor(BufferedImage bitmap,int w,int h,boolean det) throws Exception {
        float[] data=new float[3*w*h]; float[] mean={.485f,.456f,.406f},std={.229f,.224f,.225f};
        for(int c=0;c<3;c++)for(int y=0;y<h;y++)for(int x=0;x<bitmap.getWidth();x++){
            float value=((bitmap.getRGB(x,y)>>(16-8*c))&255)/255f;
            data[c*w*h+y*w+x]=det?(value-mean[c])/std[c]:(value-.5f)/.5f;
        }
        return OnnxTensor.createTensor(env,FloatBuffer.wrap(data),new long[]{1,3,h,w});
    }
    public static void main(String[] args)throws Exception{
        File dir=new File(args[0]); BufferedImage image=ImageIO.read(new File(args[1]));
        List<String> dict=Files.readAllLines(new File(dir,"ppocr_keys_v1.txt").toPath());
        try(OrtSession.SessionOptions options=new OrtSession.SessionOptions();
            OrtSession det=env.createSession(new File(dir,"ch_PP-OCRv4_det_infer.onnx").getPath(),options);
            OrtSession rec=env.createSession(new File(dir,"ch_PP-OCRv4_rec_infer.onnx").getPath(),options)){
            float ratio=Math.min(1f,960f/Math.max(image.getWidth(),image.getHeight()));
            int w=Math.max(32,Math.round(image.getWidth()*ratio/32)*32),h=Math.max(32,Math.round(image.getHeight()*ratio/32)*32);
            List<OcrPostProcess.Box> boxes;
            try(OnnxTensor input=tensor(resize(image,w,h),w,h,true);OrtSession.Result r=det.run(Collections.singletonMap(det.getInputNames().iterator().next(),input))){
                float[][][][] map=(float[][][][])r.get(0).getValue();
                System.out.println("det output [1,1,"+map[0][0].length+","+map[0][0][0].length+"]");
                boxes=OcrPostProcess.boxes(map[0][0]);
            }
            StringBuilder all=new StringBuilder();
            for(OcrPostProcess.Box box:boxes){
                int left=Math.max(0,(int)(box.left*image.getWidth())),top=Math.max(0,(int)(box.top*image.getHeight()));
                int right=Math.min(image.getWidth(),(int)Math.ceil(box.right*image.getWidth())),bottom=Math.min(image.getHeight(),(int)Math.ceil(box.bottom*image.getHeight()));
                BufferedImage crop=image.getSubimage(left,top,right-left,bottom-top);
                int width=Math.min(2048,Math.max(8,(int)Math.ceil(crop.getWidth()*48f/crop.getHeight()))),padded=Math.max(320,(width+7)/8*8);
                try(OnnxTensor input=tensor(resize(crop,width,48),padded,48,false);OrtSession.Result r=rec.run(Collections.singletonMap(rec.getInputNames().iterator().next(),input))){
                    float[][] logits=((float[][][])r.get(0).getValue())[0];
                    String text=OcrPostProcess.decode(logits,dict);
                    System.out.printf(Locale.ROOT,"box %.4f %.4f %.4f %.4f: %s%n",box.left,box.top,box.right,box.bottom,text);
                    all.append(text).append('\n');
                }
            }
            if(!all.toString().contains("离线文字识别")||!all.toString().contains("Hello")||!all.toString().contains("12345")||!all.toString().contains("English"))throw new AssertionError("real image OCR accuracy: "+all);
            System.out.println("REAL IMAGE INFERENCE PASS");
        }
    }
}
