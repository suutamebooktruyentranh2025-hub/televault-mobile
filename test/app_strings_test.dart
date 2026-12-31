import 'package:flutter_test/flutter_test.dart';
import 'package:televault/locale/app_strings.dart';

void main() {
  test('viStrings and enStrings have identical non-empty keys', () {
    final vi = viStrings();
    final en = enStrings();
    expect(vi.keys.toSet(), equals(en.keys.toSet()));

    for (final key in vi.keys) {
      expect(vi[key]!.trim(), isNotEmpty, reason: 'Empty vi string for $key');
      expect(en[key]!.trim(), isNotEmpty, reason: 'Empty en string for $key');
    }
  });

  test('required newly added UI & error keys exist in both locales', () {
    const requiredKeys = [
      'nav_shared_section',
      'nav_new',
      'settings_theme_system',
      'account_switch',
      'account_list_title',
      'account_add',
      'account_default_name',
      'drop_upload_hint',
      'preview_share_tooltip',
      'invalid_entry_name',
      'action_failed',
      'download_failed',
      'rescan_done',
      'rescan_cancelled',
      'upload_panel_collapse',
      'upload_panel_expand',
      'shared_vault_error',
      'tdlib_error_hint',
      'tdlib_encryption_key_hint',
      'tdlib_session_recovered_notice',
      'boot_retry',
      'boot_reset_session',
      'boot_reset_session_retry',
      'breadcrumb_more_folders',
      'update_section_title',
      'update_dialog_title',
      'update_dialog_subtitle',
      'update_whats_new',
      'update_item_count',
      'update_no_changelog',
      'update_skip_version',
      'update_skip_confirm_title',
      'update_skip_confirm_desc',
      'update_skip_cancel',
      'update_skip_confirm_btn',
      'update_remind_later',
      'update_now',
      'update_no_link',
      'update_banner_message',
      'update_check_tile',
      'update_check_subtitle',
      'update_checking',
      'update_up_to_date',
      'update_rate_limited',
      'update_no_releases',
      'update_error',
      'update_auto_check_title',
      'update_auto_check_subtitle',
      'update_open_source_title',
      'update_open_source_subtitle',
      'update_open_releases',
      'update_available_badge',
      'scope_dropdown_title',
      'scope_dropdown_tooltip',
      'scope_folders_hint',
      'scope_stories_hint',
      'scope_files_hint',
      'settings_tabs_title',
      'settings_tabs_hint',
      'settings_tabs_reset_order',
      'settings_tabs_collapsed_subtitle',
      'settings_tab_hidden',
      'settings_tabs_minimum_title',
      'settings_tabs_minimum_message',
      'search_scope_all',
      'search_scope_all_tooltip',
      'search_scope_folder',
      'search_scope_folder_tooltip',
      'search_scope_trash',
      'search_scope_trash_tooltip',
      'search_folders_only',
      'search_folder_hint',
      'cover_prefetch_button',
      'cover_prefetch_tooltip',
      'cover_prefetch_confirm',
      'cover_prefetch_cancel',
      'cover_prefetch_progress',
      'cover_prefetch_done',
      'cover_prefetch_empty',
      'cover_prefetch_cancelled',
      'cover_prefetch_error',
      'grid_page_range',
      'grid_page_prev',
      'grid_page_next',
      'grid_jump_to_page',
      'grid_page_item_label',
      'tvenc_vault_lock_tooltip',
      'tvenc_vault_unlock_tooltip',
      'tvenc_vault_unlocked_snack',
      'tvenc_vault_unlock_subtitle',
      'auth_edit_api_credentials',
      'telegram_api_hash_invalid',
      'auth_api_invalid_hint',
    ];
    final vi = viStrings();
    final en = enStrings();
    for (final k in requiredKeys) {
      expect(vi.containsKey(k), isTrue, reason: 'Missing vi key: $k');
      expect(en.containsKey(k), isTrue, reason: 'Missing en key: $k');
    }
  });
}
