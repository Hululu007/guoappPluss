package com.github.catvod.bean;

/** 弹幕 bean（宿主提供）。 */
public class Danmaku {

    public String name;
    public String url;

    public Danmaku() {
    }

    public static Danmaku create() {
        return new Danmaku();
    }

    public Danmaku name(String name) { this.name = name; return this; }
    public Danmaku url(String url) { this.url = url; return this; }
}
