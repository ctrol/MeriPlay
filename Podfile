# MobileVLCKit 依赖（M2-2，§3.1 双引擎）
# LGPL-2.1 合规要点：use_frameworks! 以动态 framework 嵌入 IPA，
# 用户侧可在不重编译 App 的情况下替换该框架（LGPL 允许的链接方式）。
# 构建禁用 GPL 插件：MobileVLCKit 官方二进制分发默认不含 GPL 插件。

platform :ios, '15.5'
use_frameworks! :linkage => :dynamic

target 'MeriPlay' do
  # 3.6.2 在 CocoaPods trunk 无对应 spec（3.6 仅 beta，稳定线已到 3.7.x），
  # 精确锁定已验证存在的 3.7.5，避免解析到不存在或预发布版本。
  pod 'MobileVLCKit', '3.7.5'
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      # 第三方 pod 不参与「警告即错误」（主工程策略见 project.yml）
      config.build_settings['SWIFT_TREAT_WARNINGS_AS_ERRORS'] = 'NO'
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.5'
      config.build_settings['ONLY_ACTIVE_ARCH'] = 'YES'
    end
  end
end
