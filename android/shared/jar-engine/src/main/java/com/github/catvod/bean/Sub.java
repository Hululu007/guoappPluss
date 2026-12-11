package com.github.catvod.bean;

/** 字幕 bean（宿主提供）。 */
public class Sub {

    public Integer flag;
    public String format;
    public String lang;
    public String name;
    public String url;

    public Sub() {
    }

    public static Sub create() {
        return new Sub();
    }

    public Sub flag(int flag) { this.flag = flag; return this; }
    public Sub format(String format) { this.format = format; return this; }
    public Sub lang(String lang) { this.lang = lang; return this; }
    public Sub name(String name) { this.name = name; return this; }
    public Sub url(String url) { this.url = url; return this; }
}
