package com.github.catvod.bean;

import com.google.gson.annotations.SerializedName;

/**
 * 影片条目（宿主自写 bean）：字段名与 TVBox/FongMi 的 vod_* JSON 对齐，
 * Gson 序列化后 Dart 侧按同一套字段解析。
 */
public class Vod {

    @SerializedName("vod_id")
    private String vodId;
    @SerializedName("vod_name")
    private String vodName;
    @SerializedName("vod_pic")
    private String vodPic;
    @SerializedName("vod_remarks")
    private String vodRemarks;
    @SerializedName("vod_year")
    private String vodYear;
    @SerializedName("vod_area")
    private String vodArea;
    @SerializedName("vod_lang")
    private String vodLang;
    @SerializedName("vod_actor")
    private String vodActor;
    @SerializedName("vod_director")
    private String vodDirector;
    @SerializedName("vod_content")
    private String vodContent;
    @SerializedName("vod_play_from")
    private String vodPlayFrom;
    @SerializedName("vod_play_url")
    private String vodPlayUrl;
    @SerializedName("vod_tag")
    private String vodTag;
    @SerializedName("type_name")
    private String typeName;
    @SerializedName("vod_en")
    private String vodEn;
    @SerializedName("vod_sub")
    private String vodSub;
    @SerializedName("vod_douban_score")
    private String vodDoubanScore;
    @SerializedName("vod_score")
    private String vodScore;
    @SerializedName("vod_time")
    private String vodTime;

    public Vod() {
    }

    public Vod(String vodId, String vodName, String vodPic, String vodRemarks) {
        this.vodId = vodId;
        this.vodName = vodName;
        this.vodPic = vodPic;
        this.vodRemarks = vodRemarks;
    }

    public String getVodId() { return vodId; }
    public void setVodId(String vodId) { this.vodId = vodId; }
    public String getVodName() { return vodName; }
    public void setVodName(String vodName) { this.vodName = vodName; }
    public String getVodPic() { return vodPic; }
    public void setVodPic(String vodPic) { this.vodPic = vodPic; }
    public String getVodRemarks() { return vodRemarks; }
    public void setVodRemarks(String vodRemarks) { this.vodRemarks = vodRemarks; }
    public String getVodYear() { return vodYear; }
    public void setVodYear(String vodYear) { this.vodYear = vodYear; }
    public String getVodArea() { return vodArea; }
    public void setVodArea(String vodArea) { this.vodArea = vodArea; }
    public String getVodLang() { return vodLang; }
    public void setVodLang(String vodLang) { this.vodLang = vodLang; }
    public String getVodActor() { return vodActor; }
    public void setVodActor(String vodActor) { this.vodActor = vodActor; }
    public String getVodDirector() { return vodDirector; }
    public void setVodDirector(String vodDirector) { this.vodDirector = vodDirector; }
    public String getVodContent() { return vodContent; }
    public void setVodContent(String vodContent) { this.vodContent = vodContent; }
    public String getVodPlayFrom() { return vodPlayFrom; }
    public void setVodPlayFrom(String vodPlayFrom) { this.vodPlayFrom = vodPlayFrom; }
    public String getVodPlayUrl() { return vodPlayUrl; }
    public void setVodPlayUrl(String vodPlayUrl) { this.vodPlayUrl = vodPlayUrl; }
    public String getVodTag() { return vodTag; }
    public void setVodTag(String vodTag) { this.vodTag = vodTag; }
    public String getTypeName() { return typeName; }
    public void setTypeName(String typeName) { this.typeName = typeName; }
    public String getVodEn() { return vodEn; }
    public void setVodEn(String vodEn) { this.vodEn = vodEn; }
    public String getVodSub() { return vodSub; }
    public void setVodSub(String vodSub) { this.vodSub = vodSub; }
    public String getVodDoubanScore() { return vodDoubanScore; }
    public void setVodDoubanScore(String vodDoubanScore) { this.vodDoubanScore = vodDoubanScore; }
    public String getVodScore() { return vodScore; }
    public void setVodScore(String vodScore) { this.vodScore = vodScore; }
    public String getVodTime() { return vodTime; }
    public void setVodTime(String vodTime) { this.vodTime = vodTime; }
}
