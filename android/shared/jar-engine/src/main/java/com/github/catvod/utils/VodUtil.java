package com.github.catvod.utils;

import java.util.Locale;

/** 播放工具（宿主提供）。 */
public class VodUtil {

    public static String getSubMimeType(String url) {
        String lower = url == null ? "" : url.toLowerCase(Locale.ROOT);
        if (lower.contains(".vtt")) return "text/vtt";
        if (lower.contains(".ass") || lower.contains(".ssa")) return "text/x-ssa";
        if (lower.contains(".srt")) return "application/x-subrip";
        if (lower.contains(".ttml") || lower.contains(".xml")) return "application/ttml+xml";
        return "text/plain";
    }
}
