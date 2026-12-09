package com.github.catvod.bean;

import com.google.gson.annotations.SerializedName;

/** 分类条目（宿主自写 bean）：type_id / type_name 与站点 JSON 对齐。 */
public class Class {

    @SerializedName("type_id")
    private String typeId;
    @SerializedName("type_name")
    private String typeName;
    @SerializedName("type_flag")
    private String typeFlag;

    public Class() {
    }

    public Class(String typeId, String typeName) {
        this.typeId = typeId;
        this.typeName = typeName;
    }

    public Class(String typeId, String typeName, String typeFlag) {
        this.typeId = typeId;
        this.typeName = typeName;
        this.typeFlag = typeFlag;
    }

    public String getTypeId() { return typeId; }
    public void setTypeId(String typeId) { this.typeId = typeId; }
    public String getTypeName() { return typeName; }
    public void setTypeName(String typeName) { this.typeName = typeName; }
    public String getTypeFlag() { return typeFlag; }
    public void setTypeFlag(String typeFlag) { this.typeFlag = typeFlag; }
}
