package com.github.catvod.bean;

/** 跳过片段 bean（宿主提供）。 */
public class SkipSegment {

    public String type;
    public Long start;
    public Long end;

    public SkipSegment() {
    }

    public static SkipSegment create() {
        return new SkipSegment();
    }

    public SkipSegment type(String type) { this.type = type; return this; }
    public SkipSegment start(long start) { this.start = start; return this; }
    public SkipSegment end(long end) { this.end = end; return this; }
}
