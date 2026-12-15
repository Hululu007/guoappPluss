package core

import (
	"context"
	"errors"
	"strings"
)

// nativeReviews 整剧剧评：只有声明 reviews 能力的模块（红果）
// 才有真实评论数据；无此能力的站源如实报错，应用侧据能力标记
// 隐藏入口，不挂空白页。旧模块无 reviews 字段/导出不受影响。
func (engine *nativeEngine) nativeReviews(ctx context.Context, input nativeInput) (ReviewPage, error) {
	if len(input.Cursor) > 8192 || strings.ContainsAny(input.Cursor, "\r\n\x00") {
		return ReviewPage{}, errors.New("剧评分页标记无效，请重新打开剧评")
	}
	source, sourceID, valid := SplitProviderDramaID(input.Drama.ID)
	if !valid || strings.TrimSpace(sourceID) == "" {
		return ReviewPage{}, errors.New("剧集信息无效")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return ReviewPage{}, errors.New("请选择有效站源")
	}
	provider, ok := providerAs[ReviewsProvider](p)
	if !ok {
		return ReviewPage{}, errors.New("当前片源没有提供评论数据")
	}
	page, err := provider.Reviews(ctx, sourceID, input.Cursor)
	if err != nil {
		return ReviewPage{}, err
	}
	if page.Items == nil {
		page.Items = []Review{}
	}
	if len(page.Cursor) > 8192 {
		page.Cursor, page.HasMore = "", false
	}
	if page.Cursor == "" || page.Cursor == input.Cursor {
		page.HasMore = false
	}
	return page, nil
}
