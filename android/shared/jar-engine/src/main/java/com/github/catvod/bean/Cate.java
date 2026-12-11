package com.github.catvod.bean;

/** 分类样式 bean（宿主提供）。 */
public class Cate {

    public Integer circle;
    public Integer land;
    public Float ratio;

    public Cate() {
    }

    public static Cate create() {
        return new Cate();
    }

    public Cate circle(int circle) { this.circle = circle; return this; }
    public Cate land(int land) { this.land = land; return this; }
    public Cate ratio(float ratio) { this.ratio = ratio; return this; }
}
