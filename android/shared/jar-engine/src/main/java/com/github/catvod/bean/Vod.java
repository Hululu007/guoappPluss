package com.github.catvod.bean;

/** 影片条目 bean（宿主提供，字段与 FongMi 约定一致，gson 序列化）。 */
public class Vod {

    public static class Style {
        public String type;
        public Float ratio;

        public Style() {
        }

        public Style(String type) {
            this.type = type;
        }

        public Style(String type, Float ratio) {
            this.type = type;
            this.ratio = ratio;
        }

        public static Style rect() {
            return new Style("rect");
        }

        public static Style rect(float ratio) {
            return new Style("rect", ratio);
        }

        public static Style oval() {
            return new Style("oval");
        }

        public static Style list() {
            return new Style("list");
        }

        public static Style full() {
            return new Style("full");
        }
    }

    public String vodId;
    public String vodName;
    public String vodPic;
    public String vodRemarks;
    public String vodContent;
    public String vodActor;
    public String vodDirector;
    public String vodYear;
    public String vodArea;
    public String vodTag;
    public String typeName;
    public String vodPlayFrom;
    public String vodPlayUrl;
    public String action;
    public Style style;

    public Vod() {
    }

    public Vod(String vodId, String vodName, String vodPic) {
        this.vodId = vodId;
        this.vodName = vodName;
        this.vodPic = vodPic;
    }

    public Vod(String vodId, String vodName, String vodPic, String vodRemarks) {
        this(vodId, vodName, vodPic);
        this.vodRemarks = vodRemarks;
    }

    public Vod(String vodId, String vodName, String vodPic, String vodRemarks, Style style) {
        this(vodId, vodName, vodPic, vodRemarks);
        this.style = style;
    }

    public Vod(String vodId, String vodName, String vodPic, String vodRemarks,
               Style style, String vodTag) {
        this(vodId, vodName, vodPic, vodRemarks, style);
        this.vodTag = vodTag;
    }

    public Vod(String vodId, String vodName, String vodPic, String vodRemarks, String vodTag) {
        this(vodId, vodName, vodPic, vodRemarks);
        this.vodTag = vodTag;
    }

    public Vod(String vodId, String vodName, String vodPic, String vodRemarks, boolean folder) {
        this(vodId, vodName, vodPic, vodRemarks);
        if (folder) this.vodTag = "folder";
    }

    public static Vod objectFrom(String json) {
        return new com.google.gson.Gson().fromJson(json, Vod.class);
    }

    public String getVodId() { return vodId; }
    public String getVodName() { return vodName; }
    public String getVodPic() { return vodPic; }
    public String getVodRemarks() { return vodRemarks; }
    public String getVodContent() { return vodContent; }
    public String getVodPlayFrom() { return vodPlayFrom; }
    public String getVodPlayUrl() { return vodPlayUrl; }
    public String getTypeName() { return typeName; }
    public String getAction() { return action; }
    public Style getStyle() { return style; }

    public void setVodId(String vodId) { this.vodId = vodId; }
    public void setVodName(String vodName) { this.vodName = vodName; }
    public void setVodPic(String vodPic) { this.vodPic = vodPic; }
    public void setVodRemarks(String vodRemarks) { this.vodRemarks = vodRemarks; }
    public void setVodContent(String vodContent) { this.vodContent = vodContent; }
    public void setVodActor(String vodActor) { this.vodActor = vodActor; }
    public void setVodDirector(String vodDirector) { this.vodDirector = vodDirector; }
    public void setVodYear(String vodYear) { this.vodYear = vodYear; }
    public void setVodArea(String vodArea) { this.vodArea = vodArea; }
    public void setVodTag(String vodTag) { this.vodTag = vodTag; }
    public void setTypeName(String typeName) { this.typeName = typeName; }
    public void setVodPlayFrom(String vodPlayFrom) { this.vodPlayFrom = vodPlayFrom; }
    public void setVodPlayUrl(String vodPlayUrl) { this.vodPlayUrl = vodPlayUrl; }
    public void setAction(String action) { this.action = action; }
    public void setStyle(Style style) { this.style = style; }

    public Vod action(String action) {
        this.action = action;
        return this;
    }
}
