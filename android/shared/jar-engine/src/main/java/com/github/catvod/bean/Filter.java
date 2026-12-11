package com.github.catvod.bean;

import java.util.List;

/** 筛选 bean（宿主提供）。 */
public class Filter {

    public String key;
    public String name;
    public String init;
    public List<Value> value;

    public Filter() {
    }

    public static Filter create() {
        return new Filter();
    }

    public Filter key(String key) { this.key = key; return this; }
    public Filter name(String name) { this.name = name; return this; }
    public Filter init(String init) { this.init = init; return this; }
    public Filter value(List<Value> value) { this.value = value; return this; }
}
