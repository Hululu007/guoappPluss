package core

import (
	"context"
	"strings"
	"testing"
)

// 剧评能力：声明 reviews 并导出 reviews 的模块可被识别并分页拉取；
// 旧模块（无 reviews 能力/导出）不误报能力，应用据此隐藏入口。
func TestReviewsCapabilityAndPaging(t *testing.T) {
	directory := writeTestModule(t, `{"id":"reviewtest","name":"剧评测试","runtime":"js","api":1,"adult":false,"capabilities":["search","reviews"]}`, `
module.exports = {
  categories() { return [{ id: "all", name: "全部" }]; },
  catalogPage() { return { items: [], hasMore: false }; },
  search() { return { items: [], hasMore: false }; },
  detail() { return { drama: {}, chapters: [] }; },
  resolveMedia() { throw new Error("不能播放"); },
  reviews(sourceId, cursor) {
    if (sourceId !== "123") throw new Error("该剧暂不支持剧评");
    if (cursor === "") {
      return { items: [{ id: "1", text: "好看", author: "甲", avatar: "https://a.example/x.jpg", score: "9", scoreText: "观看43分钟后点评", likeCount: 42, replyCount: 3, createdAt: 1783237142 }], cursor: "next", hasMore: true, total: 477 };
    }
    return { items: [{ id: "2", text: "第二页", author: "乙", score: "10", likeCount: 2, replyCount: 0, createdAt: 1778689221 }], cursor: "", hasMore: false, total: 477 };
  },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	provider, ok := providerAs[ReviewsProvider](p)
	if !ok {
		t.Fatal("declared reviews capability is missing")
	}
	ctx := context.Background()
	page, err := provider.Reviews(ctx, "123", "")
	if err != nil || !page.HasMore || page.Cursor != "next" || page.Total != 477 ||
		len(page.Items) != 1 || page.Items[0].Author != "甲" || page.Items[0].Score != "9" ||
		page.Items[0].LikeCount != 42 || page.Items[0].ReplyCount != 3 {
		t.Fatalf("first page = %+v, %v", page, err)
	}
	page, err = provider.Reviews(ctx, "123", page.Cursor)
	if err != nil || page.HasMore || len(page.Items) != 1 || page.Items[0].ID != "2" {
		t.Fatalf("second page = %+v, %v", page, err)
	}
	if _, err := provider.Reviews(ctx, "book-1", ""); err == nil ||
		!strings.Contains(err.Error(), "暂不支持剧评") {
		t.Fatalf("unsupported drama error = %v", err)
	}
}

func TestReviewsAbsentOnLegacyModule(t *testing.T) {
	directory := writeTestModule(t, `{"id":"legacytest","name":"旧模块","runtime":"js","api":1,"adult":false,"capabilities":["search"]}`, `
module.exports = {
  categories() { return [{ id: "all", name: "全部" }]; },
  catalogPage() { return { items: [], hasMore: false }; },
  search() { return { items: [], hasMore: false }; },
  detail() { return { drama: {}, chapters: [] }; },
  resolveMedia() { throw new Error("不能播放"); },
};`)
	module, err := readModule(directory)
	if err != nil {
		t.Fatal(err)
	}
	p := module.provider(&moduleTestHost{state: map[string][]byte{}})
	if _, ok := providerAs[ReviewsProvider](p); ok {
		t.Fatal("legacy module without reviews must not report the capability")
	}
	// 未知能力名（新版模块装到旧核心）只丢弃不报错，向后兼容。
	if got := normalizeCapabilities([]string{"reviews", "futureCapability"}); len(got) != 1 || got[0] != "reviews" {
		t.Fatalf("normalizeCapabilities = %v", got)
	}
}

func TestNativeReviewsValidation(t *testing.T) {
	engine := &nativeEngine{}
	if _, err := engine.nativeReviews(context.Background(), nativeInput{
		Drama: LibraryDrama{ID: "invalid"},
	}); err == nil || !strings.Contains(err.Error(), "剧集信息无效") {
		t.Fatalf("invalid drama error = %v", err)
	}
	if _, err := engine.nativeReviews(context.Background(), nativeInput{
		Drama:  LibraryDrama{ID: "hongguo:123"},
		Cursor: strings.Repeat("x", 8193),
	}); err == nil || !strings.Contains(err.Error(), "分页标记无效") {
		t.Fatalf("invalid cursor error = %v", err)
	}
}
