package com.github.catvod.utils;

import java.util.Arrays;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

/**
 * 媒体/字幕工具（宿主自写兼容面）：爬虫判断扩展名、拼字幕 MIME 时用。
 * getSubMimeType 把字幕扩展名（vtt/srt/ass 等，可带点或完整文件名）
 * 换成播放器认的 MIME，未知扩展名返回空串。
 */
public class VodUtil {

    public static final Set<String> SUB = new HashSet<>(Arrays.asList(
            "srt", "vtt", "ass", "ssa", "ttml", "dfxp", "sbv", "smi", "sami"));

    public static final Set<String> MEDIA = new HashSet<>(Arrays.asList(
            "mp4", "mkv", "avi", "mov", "wmv", "flv", "webm", "m4v", "ts",
            "m2ts", "mpg", "mpeg", "3gp", "rmvb", "mp3", "m4a", "aac",
            "flac", "wav", "ogg", "opus"));

    public static String getSubMimeType(String ext) {
        switch (normalizeExt(ext)) {
            case "vtt":
                return "text/vtt";
            case "srt":
                return "application/x-subrip";
            case "ass":
            case "ssa":
                return "text/x-ssa";
            case "ttml":
            case "dfxp":
                return "application/ttml+xml";
            case "sbv":
                return "text/sbv";
            case "smi":
            case "sami":
                return "application/smil+xml";
            default:
                return "";
        }
    }

    public static boolean isSub(String nameOrExt) {
        return SUB.contains(normalizeExt(nameOrExt));
    }

    public static boolean isMedia(String nameOrExt) {
        return MEDIA.contains(normalizeExt(nameOrExt));
    }

    /** 取扩展名（小写、无点）；无扩展名返回空串。 */
    public static String getExt(String name) {
        return normalizeExt(name);
    }

    /** 去掉末尾扩展名；无扩展名原样返回。 */
    public static String removeExt(String name) {
        if (name == null) return "";
        int dot = name.lastIndexOf('.');
        int slash = Math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'));
        return dot > slash + 1 ? name.substring(0, dot) : name;
    }

    /** 字节数转人类可读大小（如 1.50 GB）。 */
    public static String getSize(long bytes) {
        if (bytes < 0) return "";
        String[] units = {"B", "KB", "MB", "GB", "TB"};
        double value = bytes;
        int unit = 0;
        while (value >= 1024 && unit < units.length - 1) {
            value /= 1024;
            unit++;
        }
        return unit == 0
                ? bytes + " B"
                : String.format(Locale.ROOT, "%.2f %s", value, units[unit]);
    }

    private static String normalizeExt(String nameOrExt) {
        if (nameOrExt == null) return "";
        String value = nameOrExt.trim().toLowerCase(Locale.ROOT);
        int query = value.indexOf('?');
        if (query >= 0) value = value.substring(0, query);
        int dot = value.lastIndexOf('.');
        int slash = Math.max(value.lastIndexOf('/'), value.lastIndexOf('\\'));
        if (dot > slash) value = value.substring(dot + 1);
        return value;
    }
}
