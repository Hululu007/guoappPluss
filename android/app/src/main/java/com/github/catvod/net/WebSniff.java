package com.github.catvod.net;

import java.net.URI;
import java.util.ArrayDeque;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Queue;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * 网页嗅探静态提取（自写）：拉播放网页 HTML/JS，找其中的媒体直链，
 * iframe 递归两层。供 SpiderApi.webParse 使用；parse=1 的最终播放
 * 地址在 Dart 层还会再走一遍静态提取 + WebView 真加载嗅探。
 */
public final class WebSniff {

    private static final Pattern URL_PATTERN =
            Pattern.compile("https?://[^\\s\"'<>\\\\]+");
    private static final Pattern FRAME_PATTERN = Pattern.compile(
            "<(?:iframe|frame)\\b[^>]*\\bsrc\\s*=\\s*[\"']([^\"']+)[\"']",
            Pattern.CASE_INSENSITIVE);
    private static final Pattern MEDIA_EXT = Pattern.compile(
            "\\.(m3u8|mp4|mkv|flv|mov|webm|m4v|avi)$",
            Pattern.CASE_INSENSITIVE);
    private static final Pattern NON_MEDIA_EXT = Pattern.compile(
            "\\.(ts|jpg|jpeg|png|gif|webp|svg|ico|css|js|json|woff2?|ttf)$",
            Pattern.CASE_INSENSITIVE);

    private WebSniff() {
    }

    /** 是否可直接播放的媒体直链。 */
    public static boolean isMediaUrl(String url) {
        if (url == null) return false;
        try {
            URI uri = new URI(url.trim());
            String scheme = uri.getScheme();
            if (!"http".equalsIgnoreCase(scheme)
                    && !"https".equalsIgnoreCase(scheme)) return false;
            if (uri.getHost() == null || uri.getHost().isEmpty()) return false;
            String path = uri.getPath() == null ? "" : uri.getPath();
            if (NON_MEDIA_EXT.matcher(path).find()) return false;
            if (MEDIA_EXT.matcher(path).find()) return true;
            String whole = url.toLowerCase();
            return whole.contains("video/tos/")
                    || whole.contains("videoplayback")
                    || whole.contains("mime=video");
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * 嗅探播放网页，返回媒体直链；找不到返回空串。
     * headers 为请求头（Referer/Cookie/User-Agent 等），可为 null。
     */
    public static String sniff(String pageUrl, Map<String, String> headers) {
        if (pageUrl == null || pageUrl.trim().isEmpty()) return "";
        if (isMediaUrl(pageUrl)) return pageUrl;
        Map<String, String> requestHeaders =
                headers == null ? new HashMap<>() : new HashMap<>(headers);
        Queue<String[]> queue = new ArrayDeque<>();
        queue.add(new String[]{pageUrl, "0"});
        Set<String> seen = new HashSet<>();
        int pages = 0;
        while (!queue.isEmpty() && pages < 6) {
            String[] item = queue.poll();
            String url = item[0];
            int depth = Integer.parseInt(item[1]);
            if (!seen.add(url)) continue;
            pages++;
            Map<String, String> pageHeaders = new HashMap<>(requestHeaders);
            pageHeaders.putIfAbsent("Referer", url);
            String html;
            try {
                html = OkHttp.string(url, pageHeaders);
            } catch (Throwable e) {
                continue;
            }
            if (html == null || html.isEmpty()) continue;
            String media = extractMedia(html, url);
            if (!media.isEmpty()) return media;
            if (depth < 2) {
                Matcher frames = FRAME_PATTERN.matcher(
                        html.replace("&amp;", "&"));
                while (frames.find()) {
                    String frame = resolve(url, frames.group(1));
                    if (!frame.isEmpty()) {
                        queue.add(new String[]{frame, String.valueOf(depth + 1)});
                    }
                }
            }
        }
        return "";
    }

    /** 从 HTML/JS 文本提取媒体直链，m3u8 优先。 */
    static String extractMedia(String html, String pageUrl) {
        String text = html.replace("\\/", "/")
                .replace("&amp;", "&")
                .replace("\\u0026", "&");
        String fallback = "";
        Matcher matcher = URL_PATTERN.matcher(text);
        while (matcher.find()) {
            String candidate = matcher.group()
                    .replaceAll("[\"'<>\\\\\\s]+$", "");
            if (!isMediaUrl(candidate)) continue;
            if (candidate.toLowerCase().contains(".m3u8")) return candidate;
            if (fallback.isEmpty()) fallback = candidate;
        }
        return fallback;
    }

    private static String resolve(String base, String value) {
        if (value == null) return "";
        String trimmed = value.trim();
        if (trimmed.isEmpty() || trimmed.startsWith("javascript:")) return "";
        try {
            URI resolved = new URI(base).resolve(trimmed);
            String scheme = resolved.getScheme();
            if (!"http".equalsIgnoreCase(scheme)
                    && !"https".equalsIgnoreCase(scheme)) return "";
            return resolved.toString();
        } catch (Exception e) {
            return "";
        }
    }
}
