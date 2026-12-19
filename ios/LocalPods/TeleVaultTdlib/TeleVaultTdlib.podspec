Pod::Spec.new do |s|
  s.name                  = 'TeleVaultTdlib'
  s.version               = '1.8.65'
  s.summary               = 'Prebuilt static TDLib XCFramework for TeleVault iOS'
  s.homepage              = 'https://github.com/up9cloud/ios-libtdjson'
  s.license               = { :type => 'BSL-1.0' }
  s.author                = { 'TeleVault' => 'televault@example.com' }
  s.source                = { :path => '.' }
  s.platform              = :ios, '15.0'
  s.static_framework      = true
  s.source_files          = 'Classes/*.{h,m}'
  s.vendored_frameworks   = 'libtdjson-static.xcframework'
  s.libraries             = 'c++', 'z'
  s.pod_target_xcconfig   = {
    'DEFINES_MODULE' => 'YES',
  }
  s.user_target_xcconfig  = {
    'OTHER_LDFLAGS' => '$(inherited) -Wl,-u,_td_create_client_id -Wl,-u,_td_send -Wl,-u,_td_receive -Wl,-u,_td_execute',
  }
end
