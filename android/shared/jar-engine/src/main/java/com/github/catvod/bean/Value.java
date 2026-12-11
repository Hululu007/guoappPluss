package com.github.catvod.bean;

/** 筛选值 bean（宿主提供）。 */
public class Value {

    public String n;
    public String v;

    public Value() {
    }

    public Value(String n, String v) {
        this.n = n;
        this.v = v;
    }

    public static Value create() {
        return new Value();
    }

    public Value n(String n) { this.n = n; return this; }
    public Value v(String v) { this.v = v; return this; }
}
