import io.github.ctrixin.polaclip.OcrPostProcess;
import java.util.Arrays;
public class OcrPostProcessTest {
    public static void main(String[] args) {
        float[][] map = new float[8][12];
        for (int y=2;y<5;y++) for (int x=3;x<9;x++) map[y][x]=.9f;
        if (OcrPostProcess.boxes(map).size()!=1) throw new AssertionError("box");
        OcrPostProcess.Box box = OcrPostProcess.boxes(map).get(0);
        if (box.left >= 3f/12 || box.right <= 9f/12 || box.top >= 2f/8 || box.bottom <= 5f/8
                || box.left < 0 || box.top < 0 || box.right > 1 || box.bottom > 1) throw new AssertionError("normalized unclip");
        float[][] logits = new float[5][4];
        logits[0][1]=9; logits[1][1]=8; logits[2][0]=9; logits[3][2]=9; logits[4][2]=8;
        if (!"你好".equals(OcrPostProcess.decode(logits, Arrays.asList("你","好"," ")))) throw new AssertionError("ctc");
        float[][] repeated = {{0, 9, 0}, {9, 0, 0}, {0, 9, 0}};
        if (!"你你".equals(OcrPostProcess.decode(repeated, Arrays.asList("你")))) throw new AssertionError("blank repeat");
        float[][] spaced = {{0, 9, 0, 0}, {0, 0, 0, 9}, {0, 0, 9, 0}};
        if (!"你 好".equals(OcrPostProcess.decode(spaced, Arrays.asList("你", "好")))) throw new AssertionError("space class");
        System.out.println("ALL PASS");
    }
}
