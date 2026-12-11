package com.github.catvod.bean;

import java.util.Map;

/** DRM bean（宿主提供）。 */
public class Drm {

    public String type;
    public String key;
    public Map<String, String> header;
    public Boolean forceKey;

    public Drm() {
    }

    public static Drm create() {
        return new Drm();
    }

    public Drm type(String type) { this.type = type; return this; }
    public Drm key(String key) { this.key = key; return this; }
    public Drm header(Map<String, String> header) { this.header = header; return this; }
    public Drm forceKey(boolean forceKey) { this.forceKey = forceKey; return this; }
}
