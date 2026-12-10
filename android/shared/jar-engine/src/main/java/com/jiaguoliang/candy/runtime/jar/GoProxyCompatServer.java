package com.jiaguoliang.candy.runtime.jar;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * jar 内 Go 代理的宿主身份接口呈现（与 SpiderCompatContext 同一兼容层）。
 *
 * 带 Go 代理的 jar 会启动 Go 本地服务，Go 侧除按 jar 路径验包名外，
 * 还向宿主本地代理 http://127.0.0.1:8877/proxy?do=appSignature
 * 问宿主签名/App 名并与白名单比对。糖果没有这个接口时 Go 校验
 * 直接失败、代理起不来。这里在引擎 init 时起一个极小本地服务，
 * 与 Java 层一致地呈现白名单包名/App 名/签名，只绑回环地址，
 * 只答身份类 do 参数，其余 404，不做通用代理转发。
 *
 * 端口被占（真 FongMi 在跑等）时静默放弃，不影响 jar 本体加载。
 */
final class GoProxyCompatServer {

    static final int PORT = 8877;
    static final String COMPAT_PACKAGE = "com.fongmi.android.tv";
    static final String COMPAT_LABEL = "影视";
    /**
     * 兼容签名呈现（白名单内签名哈希，base64 SHA-1 形态）：
     * 与包名/App 名呈现同一口径，Go 侧按白名单比对。
     */
    static final String COMPAT_SIGNATURE = "U36Xil5JeJDMqa1ITLif24wiZOI=";

    private static GoProxyCompatServer instance;

    private ServerSocket server;
    private ExecutorService executor;
    private volatile boolean running;

    static synchronized void start() {
        if (instance == null) instance = new GoProxyCompatServer();
        instance.startLocked();
    }

    static synchronized void stop() {
        if (instance != null) instance.stopLocked();
    }

    private synchronized void startLocked() {
        if (running) return;
        try {
            server = new ServerSocket(
                    PORT, 16, InetAddress.getByName("127.0.0.1"));
        } catch (IOException failure) {
            // 端口被占：多半已有真宿主代理在跑，静默放弃。
            server = null;
            return;
        }
        running = true;
        executor = Executors.newCachedThreadPool(runnable -> {
            Thread thread = new Thread(runnable, "guoapp-go-proxy-compat");
            thread.setDaemon(true);
            return thread;
        });
        Thread accept = new Thread(this::acceptLoop, "guoapp-go-proxy-accept");
        accept.setDaemon(true);
        accept.start();
    }

    private synchronized void stopLocked() {
        running = false;
        if (server != null) {
            try {
                server.close();
            } catch (IOException ignored) {
            }
            server = null;
        }
        if (executor != null) {
            executor.shutdownNow();
            executor = null;
        }
    }

    private void acceptLoop() {
        while (running) {
            try {
                Socket socket = server.accept();
                ExecutorService pool = executor;
                if (pool == null) {
                    socket.close();
                    return;
                }
                pool.execute(() -> handle(socket));
            } catch (IOException failure) {
                return;
            }
        }
    }

    private void handle(Socket socket) {
        try (Socket client = socket) {
            client.setSoTimeout(5000);
            BufferedReader reader = new BufferedReader(
                    new InputStreamReader(
                            client.getInputStream(), StandardCharsets.UTF_8));
            String requestLine = reader.readLine();
            // 读完请求头，避免客户端写阻塞。
            String line;
            while ((line = reader.readLine()) != null && !line.isEmpty()) {
                // 只关心请求行。
            }
            String body = responseFor(requestLine);
            int status = body == null ? 404 : 200;
            byte[] payload = (body == null ? "" : body)
                    .getBytes(StandardCharsets.UTF_8);
            OutputStream out = client.getOutputStream();
            String head = "HTTP/1.1 " + status + (status == 200 ? " OK" : " Not Found")
                    + "\r\nContent-Type: text/plain; charset=utf-8"
                    + "\r\nContent-Length: " + payload.length
                    + "\r\nConnection: close\r\n\r\n";
            out.write(head.getBytes(StandardCharsets.UTF_8));
            out.write(payload);
            out.flush();
        } catch (IOException ignored) {
            // 单连接失败不影响服务。
        }
    }

    /** GET /proxy?do=appSignature 等身份查询；非身份查询返回 null（404）。 */
    static String responseFor(String requestLine) {
        if (requestLine == null) return null;
        String[] parts = requestLine.split(" ");
        if (parts.length < 2 || !"GET".equals(parts[0])) return null;
        String target = parts[1];
        if (!target.startsWith("/proxy")) return null;
        String action = queryValue(target, "do");
        if (action == null) return null;
        switch (action) {
            case "appSignature":
            case "signature":
                return COMPAT_SIGNATURE;
            case "appName":
            case "appLabel":
            case "name":
                return COMPAT_LABEL;
            case "packageName":
            case "package":
            case "appPackage":
                return COMPAT_PACKAGE;
            default:
                return null;
        }
    }

    private static String queryValue(String target, String key) {
        int mark = target.indexOf('?');
        if (mark < 0) return null;
        for (String pair : target.substring(mark + 1).split("&")) {
            int eq = pair.indexOf('=');
            if (eq > 0 && pair.substring(0, eq).equals(key)) {
                return pair.substring(eq + 1);
            }
        }
        return null;
    }
}
