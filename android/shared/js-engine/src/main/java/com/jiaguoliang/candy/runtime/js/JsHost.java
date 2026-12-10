package com.jiaguoliang.candy.runtime.js;

import android.util.Base64;
import android.util.Log;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import java.io.IOException;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;

import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

import okhttp3.MediaType;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;

/**
 * 注入 JS 全局的 __host 原语（catvod_shim.js 的 Java 侧）。
 *
 * 全部方法只进出字符串/数字/布尔：字节统一走 hex 字符串，
 * 避免 Rhino 与 Java 数组互操作的签名/符号坑。public 类 +
 * public 方法是 Rhino 反射调用的要求；引擎用 ClassShutter
 * 只放行本类，脚本拿不到其它 Java 类。
 *
 * 安全提示：JS 爬虫是任意代码，与 App 同进程同权限运行，
 * 这里不做沙箱隔离（与 jar/Python 引擎一致），来源可信与否
 * 由上层把关。ClassShutter 只防脚本顺手摸 Java 类库，
 * 不构成安全边界。
 */
public final class JsHost {

    private static final String TAG = "CandyJs";
    private static final Gson GSON = new Gson();
    private static final SecureRandom RANDOM = new SecureRandom();

    /** local 内存表：进程内共享，按脚本路径分命名空间。 */
    private static final ConcurrentHashMap<String, String> LOCAL =
            new ConcurrentHashMap<>();

    private static volatile OkHttpClient sharedClient;

    private final String localPrefix;

    JsHost(String localPrefix) {
        this.localPrefix = localPrefix == null ? "" : localPrefix;
    }

    private static OkHttpClient client() {
        OkHttpClient client = sharedClient;
        if (client == null) {
            synchronized (JsHost.class) {
                client = sharedClient;
                if (client == null) {
                    client = new OkHttpClient.Builder()
                            .connectTimeout(15, TimeUnit.SECONDS)
                            .readTimeout(30, TimeUnit.SECONDS)
                            .writeTimeout(30, TimeUnit.SECONDS)
                            .build();
                    sharedClient = client;
                }
            }
        }
        return client;
    }

    /**
     * 同步 HTTP 请求，返回 JSON 字符串：
     * {code,url,headers(小写名->合并值),setCookie[],content,
     *  contentBase64,error?}。网络失败不抛异常，code=0 + error，
     * 由 shim 的 req/json 决定怎么呈现（与 FongMi req 语义一致）。
     */
    public String http(String method, String url, String headersJson,
                       String body, boolean hasBody, double timeoutMs,
                       boolean followRedirects) {
        JsonObject result = new JsonObject();
        try {
            Request.Builder builder = new Request.Builder().url(url);
            String contentType = null;
            if (headersJson != null && !headersJson.isEmpty()) {
                JsonObject headers = JsonParser.parseString(headersJson)
                        .getAsJsonObject();
                for (Map.Entry<String, JsonElement> entry
                        : headers.entrySet()) {
                    String value = entry.getValue().isJsonPrimitive()
                            ? entry.getValue().getAsString() : "";
                    // OkHttp 禁止脚本设置部分头（Host/Content-Length 等），
                    // 跳过而非让整请求失败。
                    try {
                        builder.header(entry.getKey(), value);
                    } catch (IllegalArgumentException ignored) {
                        continue;
                    }
                    if (entry.getKey().equalsIgnoreCase("content-type")) {
                        contentType = value;
                    }
                }
            }
            String verb = method == null || method.isEmpty()
                    ? "GET" : method.toUpperCase(Locale.ROOT);
            RequestBody requestBody = null;
            if (hasBody) {
                MediaType mediaType = contentType != null
                        ? MediaType.parse(contentType) : null;
                if (mediaType == null) {
                    mediaType = MediaType.parse(
                            "text/plain; charset=utf-8");
                }
                requestBody = RequestBody.create(
                        body == null ? "" : body, mediaType);
            } else if (verb.equals("POST") || verb.equals("PUT")
                    || verb.equals("PATCH")) {
                requestBody = RequestBody.create(new byte[0], null);
            }
            builder.method(verb, requestBody);

            OkHttpClient client = client();
            long timeout = (long) timeoutMs;
            if (timeout > 0 || !followRedirects) {
                OkHttpClient.Builder derived = client.newBuilder()
                        .followRedirects(followRedirects)
                        .followSslRedirects(followRedirects);
                if (timeout > 0) {
                    long capped = Math.min(timeout, 120_000L);
                    derived.connectTimeout(capped, TimeUnit.MILLISECONDS)
                            .readTimeout(capped, TimeUnit.MILLISECONDS)
                            .writeTimeout(capped, TimeUnit.MILLISECONDS);
                }
                client = derived.build();
            }
            try (Response response = client.newCall(builder.build())
                    .execute()) {
                byte[] bytes = response.body() != null
                        ? response.body().bytes() : new byte[0];
                result.addProperty("code", response.code());
                result.addProperty("url", response.request().url().toString());
                JsonObject headers = new JsonObject();
                for (String name : response.headers().names()) {
                    StringBuilder joined = new StringBuilder();
                    for (String value : response.headers(name)) {
                        if (joined.length() > 0) joined.append(", ");
                        joined.append(value);
                    }
                    headers.addProperty(name.toLowerCase(Locale.ROOT),
                            joined.toString());
                }
                result.add("headers", headers);
                JsonArray setCookie = new JsonArray();
                for (String value : response.headers("Set-Cookie")) {
                    setCookie.add(value);
                }
                result.add("setCookie", setCookie);
                result.addProperty("content",
                        new String(bytes, StandardCharsets.UTF_8));
                result.addProperty("contentBase64",
                        Base64.encodeToString(bytes, Base64.NO_WRAP));
            }
        } catch (IOException | IllegalArgumentException failure) {
            result.addProperty("code", 0);
            result.addProperty("url", url == null ? "" : url);
            result.add("headers", new JsonObject());
            result.add("setCookie", new JsonArray());
            result.addProperty("content", "");
            result.addProperty("contentBase64", "");
            String message = failure.getMessage();
            result.addProperty("error",
                    message != null ? message : failure.getClass().getSimpleName());
        }
        return GSON.toJson(result);
    }

    // ---- local（内存版）----

    public String localGet(String key) {
        return LOCAL.get(localPrefix + "|" + key);
    }

    /** value 为 null 表示删除（shim 的 local.delete）。 */
    public void localSet(String key, String value) {
        String fullKey = localPrefix + "|" + key;
        if (value == null) {
            LOCAL.remove(fullKey);
        } else {
            LOCAL.put(fullKey, value);
        }
    }

    // ---- console / sleep ----

    public void log(String level, String message) {
        String text = message == null ? "" : message;
        if ("error".equals(level)) {
            Log.e(TAG, text);
        } else if ("warn".equals(level)) {
            Log.w(TAG, text);
        } else {
            Log.i(TAG, text);
        }
    }

    /** 同步睡眠，上限 30s，防爬虫 sleep 死宿主线程。 */
    public void sleep(double ms) {
        long wait = Math.min(Math.max(0L, (long) ms), 30_000L);
        if (wait <= 0) return;
        try {
            Thread.sleep(wait);
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        }
    }

    // ---- 加密原语（hex 进出）----

    public String digestHex(String algorithm, String hex) {
        try {
            MessageDigest digest = MessageDigest.getInstance(algorithm);
            return toHex(digest.digest(fromHex(hex)));
        } catch (Exception failure) {
            throw new IllegalArgumentException(
                    "摘要算法不支持：" + algorithm, failure);
        }
    }

    public String hmacHex(String algorithm, String hexMessage, String hexKey) {
        try {
            String macAlgorithm = "Hmac" + algorithm.replace("-", "");
            Mac mac = Mac.getInstance(macAlgorithm);
            mac.init(new SecretKeySpec(fromHex(hexKey), macAlgorithm));
            return toHex(mac.doFinal(fromHex(hexMessage)));
        } catch (Exception failure) {
            throw new IllegalArgumentException(
                    "HMAC 算法不支持：" + algorithm, failure);
        }
    }

    /**
     * 分组密码：algorithm=AES/DES/DESede，mode=CBC/ECB/CFB/OFB/CTR/GCM，
     * padding=PKCS5Padding/NoPadding（ZeroPadding 由 shim 侧补齐）。
     * GCM 密文含尾部 tag（javax 形态），iv 为 nonce。
     */
    public String cipherHex(boolean encrypt, String algorithm, String mode,
                            String padding, String hexData, String hexKey,
                            String hexIv) {
        try {
            String transformation = algorithm + "/" + mode + "/" + padding;
            Cipher cipher = Cipher.getInstance(transformation);
            SecretKeySpec key = new SecretKeySpec(fromHex(hexKey), algorithm);
            int opMode = encrypt ? Cipher.ENCRYPT_MODE : Cipher.DECRYPT_MODE;
            if (mode.equals("ECB")) {
                cipher.init(opMode, key);
            } else if (mode.equals("GCM")) {
                cipher.init(opMode, key,
                        new GCMParameterSpec(128, fromHex(hexIv)));
            } else {
                cipher.init(opMode, key,
                        new IvParameterSpec(fromHex(hexIv)));
            }
            return toHex(cipher.doFinal(fromHex(hexData)));
        } catch (Exception failure) {
            throw new IllegalArgumentException("加解密失败（" + algorithm
                    + "/" + mode + "/" + padding + "）：" + failure.getMessage(),
                    failure);
        }
    }

    public String randomHex(double bytes) {
        int size = Math.max(1, Math.min(4096, (int) bytes));
        byte[] buffer = new byte[size];
        RANDOM.nextBytes(buffer);
        return toHex(buffer);
    }

    // ---- 编码转换（hex 中转）----

    public String utf8ToHex(String text) {
        return toHex((text == null ? "" : text)
                .getBytes(StandardCharsets.UTF_8));
    }

    public String hexToUtf8(String hex) {
        return new String(fromHex(hex), StandardCharsets.UTF_8);
    }

    /** 按指定字符集解码（如 GBK 页面），未知字符集回落 UTF-8。 */
    public String hexToString(String hex, String charset) {
        Charset cs;
        try {
            cs = Charset.forName(charset == null || charset.isEmpty()
                    ? "UTF-8" : charset);
        } catch (Exception unknown) {
            cs = StandardCharsets.UTF_8;
        }
        return new String(fromHex(hex), cs);
    }

    public String base64ToHex(String base64) {
        String text = base64 == null ? "" : base64.replaceAll("\\s", "");
        return toHex(Base64.decode(text, Base64.DEFAULT));
    }

    public String hexToBase64(String hex) {
        return Base64.encodeToString(fromHex(hex), Base64.NO_WRAP);
    }

    public String latin1ToHex(String text) {
        return toHex((text == null ? "" : text)
                .getBytes(StandardCharsets.ISO_8859_1));
    }

    public String hexToLatin1(String hex) {
        return new String(fromHex(hex), StandardCharsets.ISO_8859_1);
    }

    // ---- hex 工具 ----

    private static String toHex(byte[] bytes) {
        StringBuilder sb = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            sb.append(Character.forDigit((b >> 4) & 0xf, 16));
            sb.append(Character.forDigit(b & 0xf, 16));
        }
        return sb.toString();
    }

    private static byte[] fromHex(String hex) {
        String text = hex == null ? "" : hex.trim();
        if (text.length() % 2 == 1) text = "0" + text;
        byte[] bytes = new byte[text.length() / 2];
        for (int i = 0; i < bytes.length; i++) {
            int high = Character.digit(text.charAt(i * 2), 16);
            int low = Character.digit(text.charAt(i * 2 + 1), 16);
            if (high < 0 || low < 0) {
                throw new IllegalArgumentException("hex 字符串不合法");
            }
            bytes[i] = (byte) ((high << 4) | low);
        }
        return bytes;
    }
}
