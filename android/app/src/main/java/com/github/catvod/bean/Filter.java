package com.github.catvod.bean;

import java.util.List;

/** 分类筛选器（宿主自写 bean）：key/name/value，value 为 {n,v} 选项列表。 */
public class Filter {

    private String key;
    private String name;
    private List<Value> value;

    public Filter() {
    }

    public Filter(String key, String name, List<Value> value) {
        this.key = key;
        this.name = name;
        this.value = value;
    }

    public String getKey() { return key; }
    public void setKey(String key) { this.key = key; }
    public String getName() { return name; }
    public void setName(String name) { this.name = name; }
    public List<Value> getValue() { return value; }
    public void setValue(List<Value> value) { this.value = value; }

    public static class Value {
        private String n;
        private String v;

        public Value() {
        }

        public Value(String n, String v) {
            this.n = n;
            this.v = v;
        }

        public String getN() { return n; }
        public void setN(String n) { this.n = n; }
        public String getV() { return v; }
        public void setV(String v) { this.v = v; }
    }
}
