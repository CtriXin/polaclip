package io.github.ctrixin.polaclip;
import java.nio.charset.StandardCharsets;
import java.text.Normalizer;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.PBEKeySpec;
import javax.crypto.spec.SecretKeySpec;
/** Canonical Protocol v3 §18.13 JSON .pcvault container. */
public final class VaultExport {
 public static final int PBKDF2_ITERATIONS=600000, MAX_ITERATIONS=10000000;
 private static final int SALT_LEN=16, NONCE_LEN=12, TAG_BITS=128, KEY_BITS=256;
 private static final SecureRandom RND=new SecureRandom();
 private static final Set<String> MEMBERS=new HashSet<>(Arrays.asList("format","v","kdf","iterations","salt","nonce","payload"));
 private VaultExport(){}
 private static String b64(byte[] b){return java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(b);}
 private static byte[] unb64(String s){if(s==null||!s.matches("[A-Za-z0-9_-]*"))throw new IllegalArgumentException("bad b64u");return java.util.Base64.getUrlDecoder().decode(s);}
 private static SecretKey derive(byte[] passwordUtf8,byte[] salt,int it) throws Exception {PBEKeySpec p=new PBEKeySpec(new String(passwordUtf8==null?new byte[0]:passwordUtf8,StandardCharsets.UTF_8).toCharArray(),salt,it,KEY_BITS);try{return new SecretKeySpec(SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(p).getEncoded(),"AES");}finally{p.clearPassword();}}
 private static byte[] nfc(char[] pw){return Normalizer.normalize(new String(pw==null?new char[0]:pw),Normalizer.Form.NFC).getBytes(StandardCharsets.UTF_8);}
 public static byte[] seal(String plaintext,char[] password)throws Exception{byte[] salt=new byte[SALT_LEN],nonce=new byte[NONCE_LEN];RND.nextBytes(salt);RND.nextBytes(nonce);Cipher c=Cipher.getInstance("AES/GCM/NoPadding");c.init(Cipher.ENCRYPT_MODE,derive(nfc(password),salt,PBKDF2_ITERATIONS),new GCMParameterSpec(TAG_BITS,nonce));c.updateAAD("PCVAULT1".getBytes(StandardCharsets.US_ASCII));String payload=b64(c.doFinal((plaintext==null?"":plaintext).getBytes(StandardCharsets.UTF_8)));java.util.LinkedHashMap<String,Object> m=new java.util.LinkedHashMap<>();m.put("format","pcvault");m.put("v",1L);m.put("kdf","PBKDF2-SHA256");m.put("iterations",(long)PBKDF2_ITERATIONS);m.put("salt",b64(salt));m.put("nonce",b64(nonce));m.put("payload",payload);return MiniJson.stringify(m).getBytes(StandardCharsets.UTF_8);}
 public static boolean isVault(byte[] blob){try{parseEnvelope(blob);return true;}catch(Exception e){return false;}}
 private static Map<String,Object> parseEnvelope(byte[] blob){if(blob==null||blob.length>96*1024*1024)throw new IllegalArgumentException("bad vault size");String s=new String(blob,StandardCharsets.UTF_8);if(s.startsWith("\ufeff"))throw new IllegalArgumentException("BOM");Map<String,Object> m=MiniJson.asObject(MiniJson.parse(s));if(m.size()!=7||!MEMBERS.equals(m.keySet()))throw new IllegalArgumentException("vault members");if(!"pcvault".equals(m.get("format"))||!(m.get("v") instanceof Number)||((Number)m.get("v")).longValue()!=1||!"PBKDF2-SHA256".equals(m.get("kdf")))throw new IllegalArgumentException("vault header");long it=((Number)m.get("iterations")).longValue();if(it<PBKDF2_ITERATIONS||it>MAX_ITERATIONS)throw new IllegalArgumentException("iterations");byte[] salt=unb64((String)m.get("salt")),nonce=unb64((String)m.get("nonce")),payload=unb64((String)m.get("payload"));if(salt.length!=SALT_LEN||nonce.length!=NONCE_LEN||payload.length<16)throw new IllegalArgumentException("vault lengths");return m;}
 /** Decrypts with the passphrase's raw UTF-8 bytes — the caller decides whether to NFC-normalize first (§18.13). */
 public static byte[] openRaw(byte[] blob,byte[] passwordUtf8)throws Exception{Map<String,Object> m=parseEnvelope(blob);int it=((Number)m.get("iterations")).intValue();byte[] salt=unb64((String)m.get("salt")),nonce=unb64((String)m.get("nonce")),payload=unb64((String)m.get("payload"));Cipher c=Cipher.getInstance("AES/GCM/NoPadding");c.init(Cipher.DECRYPT_MODE,derive(passwordUtf8,salt,it),new GCMParameterSpec(TAG_BITS,nonce));c.updateAAD("PCVAULT1".getBytes(StandardCharsets.US_ASCII));return c.doFinal(payload);}
 public static String open(byte[] blob,char[] password)throws Exception{return new String(openRaw(blob,nfc(password)),StandardCharsets.UTF_8);}
}
