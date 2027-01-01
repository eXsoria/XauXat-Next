// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared.
// 2026-12-22 · Lista ligada ao histórico do contacto. Ver ios/NOTICE.md.

// Interface de eXsoria/XauXat 8d263036, XauXatHomeView.swift (AGPL-3.0-only).
import SwiftUI

// Recortes da 0.0.1 adaptados de ProfileImage e ImageUtils.swift.
// Copyright © 2022 SimpleX Chat. Ver ios/NOTICE.md.
struct XauXatAvatar: View {
    enum Placement: CaseIterable {
        case row, title, member, more, details

        var size: CGFloat {
            switch self {
            case .row: return 50
            case .title: return 32
            case .member: return 34
            case .more: return 48
            case .details: return 192
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    let placement: Placement
    let image: CGImage?

    var body: some View {
        let size = placement.size
        Group {
            if let image {
                // Preserve the original placement until the person chooses a shape.
                let fallback = placement == .details ? XauChatShape.defaultPhoto : Double(size)
                Image(decorative: image, scale: 1)
                    .renderingMode(.original)
                    .resizable().scaledToFill()
                    .modifier(XauProfileImageFrame(size: size, fallback: fallback))
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFit()
                    .foregroundStyle(XauXatPalette(colorScheme).raised)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .privacySensitive()
    }
}

// Keep the local number separate from the peer-controlled display name.
// It never enters a message, the share sheet or a QR payload.
struct XauContactNumber: View {
    let number: Int

    var body: some View {
        Text(verbatim: "#\(number)")
            .font(.caption.monospacedDigit().weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Color.secondary.opacity(0.10), in: Capsule())
            .fixedSize()
            .accessibilityLabel("Conversa local \(number)")
    }
}

struct XauUnreadBadge: View {
    let unread: Int
    let palette: XauXatPalette

    var body: some View {
        Text(verbatim: "\(unread)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(palette.ivoryInk)
            .frame(minWidth: 21, minHeight: 21)
            .background(palette.ivory, in: Circle())
            .fixedSize()
            .accessibilityLabel(unread == 1 ? Text("1 mensagem não lida") : Text("\(unread) mensagens não lidas"))
    }
}

struct XauXatChatRow: View {
    @Environment(\.xauRowRevealed) private var revealed
    let localNumber: Int?
    let snapshot: PairedSnapshot
    let unread: Int
    var contactStyle = false
    var locked = false
    var muted = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase

    private var detail: String {
        if locked { return "Conversa trancada" }
        if contactStyle {
            let bio = snapshot.details.bio.trimmingCharacters(in: .whitespacesAndNewlines)
            return bio.isEmpty ? "Sem biografia" : bio
        }
        if snapshot.rows.last?.markedDeleted == true { return "Marcada como eliminada" }
        return snapshot.rows.last.map { MessageFormatting.preview($0.displayText, truncated: $0.live) }
            ?? "Ainda sem mensagens"
    }

    var body: some View {
        let palette = XauXatPalette(scheme)
        if phase == .active, snapshot.phase.hasHistory {
            HStack(spacing: 14) {
                XauXatAvatar(placement: .row, image: snapshot.photo?.thumbnail)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: snapshot.contactName)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        if let localNumber { XauContactNumber(number: localNumber) }
                        if muted && !locked && !contactStyle {
                            Image(systemName: "speaker.slash.fill")
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                                .accessibilityLabel("Conversa silenciada")
                        }
                        Spacer(minLength: 10)
                        if !locked, snapshot.phase == .blocked {
                            Image(systemName: "hand.raised.fill")
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                                .accessibilityLabel("Contacto bloqueado")
                        } else if !locked, !contactStyle, !revealed, let last = snapshot.rows.last {
                            if last.deletePending || last.editPending || last.liveFinishing || last.state == .rejected ||
                                last.state == .uncertain || last.state == .queued || last.state == .sending {
                                Text(verbatim: last.status)
                                    .font(.system(size: 11)).foregroundStyle(palette.muted).lineLimit(1)
                            } else if let date = last.createdAt {
                                xauListTimestamp(date)
                                    .font(.system(size: 11)).foregroundStyle(palette.faint).lineLimit(1)
                            }
                        }
                    }
                    HStack(spacing: 7) {
                        if locked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.faint)
                                .accessibilityHidden(true)
                        }

                        Text(verbatim: detail)
                            .font(.system(size: 13.5, weight: .regular))
                            .italic(!locked && !contactStyle && snapshot.rows.last?.markedDeleted == true)
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)

                        Spacer(minLength: 8)
                        if contactStyle {
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.faint).accessibilityHidden(true)
                        } else if unread > 0 && !locked {
                            XauUnreadBadge(unread: unread, palette: palette)
                        }
                    }
                }
                .offset(y: 1)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.line.opacity(0.40))
                    .frame(height: 0.5)
                    .padding(.leading, 64)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Abre esta conversa")
            .accessibilityIdentifier("chat.row")
            .privacySensitive()
        }
    }
}

// ChatTypes.swift, eXsoria/XauXat 8d263036. Copyright © 2022 SimpleX Chat.
// AGPL-3.0-only. Ver ios/NOTICE.md.
private let msgTimeFormat = Date.FormatStyle.dateTime.hour().minute()
private let msgDateFormat = Date.FormatStyle.dateTime.day(.twoDigits).month(.twoDigits)
private let msgDateYearFormat = Date.FormatStyle.dateTime.day(.twoDigits).month(.twoDigits).year(.twoDigits)

func xauListTimestamp(_ date: Date) -> Text {
    Text(verbatim: date.formatted(
        xauListRecent(date)
        ? msgTimeFormat
        : Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        ? msgDateFormat
        : msgDateYearFormat
    ))
}

private func xauListRecent(_ date: Date) -> Bool {
    let now = Date()
    let calendar = Calendar.current

    guard let previousDay = calendar.date(byAdding: DateComponents(day: -1), to: now),
          let previousDay18 = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: previousDay),
          let currentDay00 = calendar.date(bySettingHour: 0, minute: 0, second: 0, of: now),
          let currentDay12 = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) else {
        return false
    }

    let isSameDay = calendar.isDate(date, inSameDayAs: now)
    return isSameDay || (now < currentDay12 && date >= previousDay18 && date < currentDay00)
}
