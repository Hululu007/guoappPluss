package com.github.catvod.bean;

import com.google.gson.Gson;
import com.google.gson.reflect.TypeToken;

import java.util.List;
import java.util.Objects;

/** 分类 bean（宿主提供）。 */
public class Class {

    public String typeId;
    public String typeName;
    public String typeFlag;

    public Class() {
    }

    public Class(String typeId) {
        this.typeId = typeId;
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

    public static List<Class> arrayFrom(String json) {
        return new Gson().fromJson(json, new TypeToken<List<Class>>() {}.getType());
    }

    public String getTypeId() { return typeId; }
    public String getTypeName() { return typeName; }
    public String getTypeFlag() { return typeFlag; }
    public void setTypeId(String typeId) { this.typeId = typeId; }
    public void setTypeName(String typeName) { this.typeName = typeName; }
    public void setTypeFlag(String typeFlag) { this.typeFlag = typeFlag; }

    @Override
    public boolean equals(Object other) {
        return other instanceof Class && Objects.equals(typeId, ((Class) other).typeId);
    }

    @Override
    public int hashCode() {
        return Objects.hashCode(typeId);
    }
}
