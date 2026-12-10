package com.github.catvod.net;

import okhttp3.OkHttpClient;

/** 爬虫宿主网络句柄（自写兼容面）：Spider.net 字段类型，内部复用宿主 OkHttp。 */
public class Net {

    public OkHttpClient client() {
        return OkHttp.client();
    }
}
