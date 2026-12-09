package com.github.catvod.bean;

/** 弹幕条目（宿主自写 bean）：播放结果里的 danmaku 列表元素。 */
public class Danmaku {

    private String name;
    private String url;

    public Danmaku() {
    }

    public Danmaku(String name, String url) {
        this.name = name;
        this.url = url;
    }

    public String getName() { return name; }
    public void setName(String name) { this.name = name; }
    public String getUrl() { return url; }
    public void setUrl(String url) { this.url = url; }
}
