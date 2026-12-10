package com.github.catvod.net;

import java.util.Map;

import okhttp3.Request;
import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;
import okio.ByteString;

/**
 * WebSocket 句柄（自写兼容面）：部分 csp_* jar 引用
 * {@code net.NetSocket} 做弹幕/直播长连接，宿主缺类即整站
 * 加载失败。基于宿主 OkHttp 真连，事件回调 Listener。
 */
public final class NetSocket implements AutoCloseable {

    public interface Listener {
        void accept(NetSocket socket, Event event);
    }

    /** 连接事件：type=open/message/closing/closed/failure。 */
    public static final class Event {
        public final String type;
        public final String text;
        public final byte[] bytes;
        public final int code;
        public final Throwable error;

        Event(String type, String text, byte[] bytes, int code,
              Throwable error) {
            this.type = type;
            this.text = text;
            this.bytes = bytes;
            this.code = code;
            this.error = error;
        }
    }

    private final Listener listener;
    private volatile WebSocket socket;

    NetSocket(String url, Map<String, String> headers, Listener listener) {
        this.listener = listener;
        Request.Builder builder = new Request.Builder().url(url);
        if (headers != null) {
            for (Map.Entry<String, String> entry : headers.entrySet()) {
                if (entry.getKey() != null && entry.getValue() != null) {
                    builder.header(entry.getKey(), entry.getValue());
                }
            }
        }
        socket = OkHttp.client().newWebSocket(builder.build(),
                new WebSocketListener() {
                    @Override
                    public void onOpen(WebSocket webSocket, Response response) {
                        emit(new Event("open", null, null, 0, null));
                    }

                    @Override
                    public void onMessage(WebSocket webSocket, String text) {
                        emit(new Event("message", text, null, 0, null));
                    }

                    @Override
                    public void onMessage(WebSocket webSocket,
                                          ByteString bytes) {
                        emit(new Event("message", null,
                                bytes.toByteArray(), 0, null));
                    }

                    @Override
                    public void onClosing(WebSocket webSocket, int code,
                                          String reason) {
                        emit(new Event("closing", reason, null, code, null));
                    }

                    @Override
                    public void onClosed(WebSocket webSocket, int code,
                                         String reason) {
                        emit(new Event("closed", reason, null, code, null));
                    }

                    @Override
                    public void onFailure(WebSocket webSocket,
                                          Throwable error, Response response) {
                        emit(new Event("failure", null, null, 0, error));
                    }
                });
    }

    private void emit(Event event) {
        Listener current = listener;
        if (current != null) {
            try {
                current.accept(this, event);
            } catch (Throwable ignored) {
            }
        }
    }

    public boolean send(String text) {
        WebSocket current = socket;
        return current != null && text != null && current.send(text);
    }

    public boolean send(byte[] bytes) {
        WebSocket current = socket;
        return current != null && bytes != null
                && current.send(ByteString.of(bytes));
    }

    public void cancel() {
        WebSocket current = socket;
        socket = null;
        if (current != null) current.cancel();
    }

    @Override
    public void close() {
        WebSocket current = socket;
        socket = null;
        if (current != null) current.close(1000, null);
    }
}
