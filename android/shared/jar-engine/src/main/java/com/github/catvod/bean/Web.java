package com.github.catvod.bean;

import java.util.List;

/** 网页播放 bean（宿主提供）。 */
public class Web {

    public static class Cookie {
        public String url;
        public List<String> keys;

        public Cookie() {
        }

        public static Cookie create() {
            return new Cookie();
        }

        public Cookie url(String url) { this.url = url; return this; }
        public Cookie keys(List<String> keys) { this.keys = keys; return this; }
    }

    public String mode;
    public String url;
    public List<Cookie> cookie;

    public Web() {
    }

    public static Web create() {
        return new Web();
    }

    public Web mode(String mode) { this.mode = mode; return this; }
    public Web url(String url) { this.url = url; return this; }
    public Web cookie(List<Cookie> cookie) { this.cookie = cookie; return this; }
}
