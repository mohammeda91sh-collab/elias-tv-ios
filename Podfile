platform :ios, '15.0'
use_frameworks! :linkage => :static

target 'EliasTV' do
  # Embedded VLC engine: live .ts, MKV, HEVC — the formats
  # AVPlayer/Safari stutter on. Without this pod the app still
  # builds with AVPlayer only (VLCPlayerEngine.swift stub).
  pod 'MobileVLCKit', '~> 3.6'
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
      config.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
    end
  end
end
