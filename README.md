# weekly-work-planner-v2

週間業務予定表の後継版・開発用リポジトリです。既存V1の本番アプリ、データ、GitHub Pages設定には変更を加えません。

## 開発プレビュー

- エントリーポイント: `index.html`
- 想定プレビューURL: https://a-ichihara.github.io/weekly-work-planner-v2/
- GitHub Pagesの公開設定・反映状態は別途確認が必要です。

## 現在の実装

### 作業実績画面（初期版）
- Supabase Authによるログイン
- タイマー開始・一時停止・再開・停止・取消
- タイマー状態のDB保存と再読込
- 手入力（複数の作業区間・休憩・日付またぎ）
- 作業実績一覧、期間検索、ページ送り
- 完了実績の編集、ゴミ箱への移動、復元
- 月別・日別・物件別・作業内容別の集計
- Excel（.xlsx）出力（一覧全ページを対象）

### データベース
- V2専用テーブルは `private` スキーマに分離
- クライアントからは `api` スキーマのRPC関数を利用
- `api` スキーマはData APIに公開済み
- `api` スキーマのUSAGEおよびRPC実行権限は認証済みユーザーのみ
- 匿名ユーザーには `api` スキーマのUSAGE・RPC実行権限を付与しない
- サービスロールキーはフロントエンドに含めない

## 開発・テスト上の注意

- この画面はV2の初期プレビューです。既存V1の週間予定表機能をまだ移植・統合していません。
- Museからの自動登録・インポート画面は未実装です。
- SupabaseのRPC疎通・ブラウザ操作・実ユーザーでのE2Eテストは未完了です。
- GitHub Pagesの公開設定が有効でない場合、想定URLでは表示されません。
- 本番利用前に、ログイン・タイマー復元・手入力・編集・削除/復元・集計・Excel出力を実ブラウザで検証してください。

## 技術構成

- 静的HTML / CSS / JavaScript
- Supabase Auth / Postgres RPC
- `@supabase/supabase-js` v2（CDN）
- SheetJS（Excel出力、CDN）
