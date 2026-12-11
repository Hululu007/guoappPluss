package com.github.catvod.bean;

/** 首页样式 bean（宿主提供）。 */
public class Style {

    public String type;
    public float ratio;

    public Style() {
    }

    public static Style create() {
        return new Style();
    }

    public Style type(String type) { this.type = type; return this; }
    public Style ratio(float ratio) { this.ratio = ratio; return this; }
}
