package com.github.catvod.bean;

/** 字幕条目（宿主自写 bean）：播放结果里的 subs 列表元素。 */
public class Sub {

    private String name;
    private String lang;
    private String url;
    private String format;

    public Sub() {
    }

    public Sub(String name, String lang, String url, String format) {
        this.name = name;
        this.lang = lang;
        this.url = url;
        this.format = format;
    }

    public String getName() { return name; }
    public void setName(String name) { this.name = name; }
    public String getLang() { return lang; }
    public void setLang(String lang) { this.lang = lang; }
    public String getUrl() { return url; }
    public void setUrl(String url) { this.url = url; }
    public String getFormat() { return format; }
    public void setFormat(String format) { this.format = format; }
}
