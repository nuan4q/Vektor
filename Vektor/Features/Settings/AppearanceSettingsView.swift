import SwiftUI
import VektorCore

struct AppearanceSettingsView: View {
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    List {
      Section {
        Picker("Тема", selection: $settings.themeMode) {
          ForEach(AppThemeMode.allCases) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .pickerStyle(.segmented)
      } header: {
        VKSectionHeader("Тема")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        HStack(spacing: VektorTheme.Spacing.m) {
          ForEach(VektorAccentPreset.allCases) { preset in
            let isSelected = settings.accentPresetRaw == preset.rawValue
            Button {
              withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
                settings.accentPresetRaw = preset.rawValue
              }
            } label: {
              VStack(spacing: 6) {
                ZStack {
                  Circle()
                    .fill(preset.color)
                    .frame(width: 34, height: 34)
                  if isSelected {
                    Circle()
                      .strokeBorder(VektorTheme.textPrimary, lineWidth: 2)
                      .frame(width: 42, height: 42)
                    Image(systemName: "checkmark")
                      .font(.caption.weight(.bold))
                      .foregroundStyle(.white)
                  }
                }
                .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)

                Text(preset.displayName)
                  .font(.caption2)
                  .foregroundStyle(isSelected ? VektorTheme.textPrimary : VektorTheme.textSecondary)
                  .lineLimit(1)
              }
              .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Акцент: \(preset.displayName)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
          }
        }
        .padding(.vertical, 4)
      } header: {
        VKSectionHeader("Акцентный цвет")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        VStack(alignment: .leading, spacing: VektorTheme.Spacing.s) {
          HStack {
            Text("Размер текста ответов")
            Spacer()
            Text(stepLabel(settings.answerTextSizeStep))
              .font(VektorTypography.mono)
              .foregroundStyle(VektorTheme.textSecondary)
              .contentTransition(.numericText())
          }
          Slider(
            value: Binding(
              get: { Double(settings.answerTextSizeStep) },
              set: { settings.answerTextSizeStep = Int($0.rounded()) }
            ),
            in: -2...3,
            step: 1
          )
        }

        Toggle("Шрифт с засечками в ответах", isOn: $settings.useSerifForAnswers)

        Picker("Плотность", selection: $settings.layoutDensity) {
          ForEach(LayoutDensity.allCases) { density in
            Text(density.title).tag(density)
          }
        }
      } header: {
        VKSectionHeader("Типографика и плотность")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
          ForEach(ThinkingAnimationStyle.allCases) { style in
            let isSelected = settings.thinkingStyle == style
            Button {
              withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
                settings.thinkingStyle = style
              }
            } label: {
              VStack(spacing: 8) {
                StreamingIndicator(label: nil, style: style)
                  .frame(height: 24)
                Text(style.title)
                  .font(.caption.weight(isSelected ? .semibold : .regular))
                  .foregroundStyle(isSelected ? VektorTheme.textPrimary : VektorTheme.textSecondary)
                  .lineLimit(1)
              }
              .frame(maxWidth: .infinity)
              .padding(.vertical, 12)
              .padding(.horizontal, 8)
              .background(
                VektorTheme.surfaceSecondary,
                in: RoundedRectangle(cornerRadius: VektorTheme.Radius.m, style: .continuous)
              )
              .overlay {
                if isSelected {
                  RoundedRectangle(cornerRadius: VektorTheme.Radius.m, style: .continuous)
                    .strokeBorder(accent, lineWidth: 1.75)
                }
              }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
          }
        }
        .padding(.vertical, 4)
      } header: {
        VKSectionHeader("Анимация думания (10 стилей)")
      } footer: {
        Text("Плавная 60fps-анимация синхронизируется с Apple Watch.")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 12) {
            ForEach(ChatBackgroundShader.allCases) { shader in
              let isSelected = settings.chatBackgroundShader == shader
              Button {
                withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
                  settings.chatBackgroundShader = shader
                }
              } label: {
                VStack(spacing: 6) {
                  ZStack(alignment: .topTrailing) {
                    ChatShaderBackgroundView(shader: shader, isActive: true)
                      .frame(width: 112, height: 140)
                      .clipShape(RoundedRectangle(cornerRadius: VektorTheme.Radius.l, style: .continuous))
                      .overlay {
                        RoundedRectangle(cornerRadius: VektorTheme.Radius.l, style: .continuous)
                          .strokeBorder(isSelected ? accent : VektorTheme.separator.opacity(0.6), lineWidth: isSelected ? 2.2 : 0.75)
                      }

                    if isSelected {
                      Image(systemName: "checkmark.circle.fill")
                        .font(.callout)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, accent)
                        .padding(7)
                    }
                  }

                  Text(shader.title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? VektorTheme.textPrimary : VektorTheme.textSecondary)
                    .lineLimit(1)
                    .frame(width: 112)
                }
              }
              .buttonStyle(.plain)
              .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
          }
          .padding(.vertical, 4)
        }
      } header: {
        VKSectionHeader("Шейдер фона чата (Metal GPU)")
      } footer: {
        Text("Живые GPU-шейдеры работают на 30–60fps, адаптируются под светлую/тёмную тему и мягко усиливаются во время ответа модели.")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            Circle().fill(accent).frame(width: 6, height: 6)
            Text("Пример ответа")
              .font(VektorTypography.micro.weight(.medium))
              .foregroundStyle(VektorTheme.textSecondary)
          }
          Text("Минималистичная типографика позволяет сфокусироваться на смысле ответа, а не на интерфейсе.")
            .font(settings.useSerifForAnswers ? VektorTypography.bodySerif : VektorTypography.body)
            .environment(\.dynamicTypeSize, settings.answerDynamicTypeSize)
            .foregroundStyle(VektorTheme.textPrimary)
            .animation(VektorTheme.snappySpring(reduceMotion: reduceMotion), value: settings.answerTextSizeStep)
        }
        .padding(.vertical, 4)
      } header: {
        VKSectionHeader("Предпросмотр")
      }
      .listRowBackground(VektorTheme.background)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Оформление")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func stepLabel(_ step: Int) -> String {
    if step == 0 { return "Обычный" }
    return step > 0 ? "+\(step)" : "\(step)"
  }
}
