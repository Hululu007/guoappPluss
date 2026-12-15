package core

import (
	"encoding/json"
	"strings"
	"testing"
)

// 指标分色断链回归：rankingResponseItem 必须把 metricType 透传到
// JSON，Dart 侧 RankingItem.metricType/isUpcoming 才有值。
func TestRankingResponseItemMetricType(t *testing.T) {
	item := rankingResponseItem{
		Rank:       1,
		Metric:     "12.3万人预约",
		MetricType: "expect",
	}
	body, err := json.Marshal(item)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(body), `"metricType":"expect"`) {
		t.Fatalf("metricType 未透传: %s", body)
	}
	if !strings.Contains(string(body), `"metric":"12.3万人预约"`) {
		t.Fatalf("metric 未透传: %s", body)
	}
	// 旧缓存无口径时 omitempty，不输出空字段。
	body, err = json.Marshal(rankingResponseItem{Rank: 2})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(body), "metricType") {
		t.Fatalf("空 metricType 不应输出: %s", body)
	}
}
