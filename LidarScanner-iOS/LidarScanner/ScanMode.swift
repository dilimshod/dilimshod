import simd
import Foundation

enum ScanMode: String, CaseIterable, Identifiable {
    case cloud, mesh, depth, measure, road, room

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cloud: return "Облако"
        case .mesh: return "Сетка"
        case .depth: return "Глубина"
        case .measure: return "Рулетка"
        case .road: return "Дорога"
        case .room: return "Комната"
        }
    }

    var hint: String {
        switch self {
        case .cloud: return "Медленно ведите iPhone, точки накапливаются (до 5 м)"
        case .mesh: return "Сетка ARKit, цвет — класс поверхности"
        case .depth: return "Живая карта глубины. Кнопка в центре сохраняет кадр"
        case .measure: return "Наведите прицел на точку и нажмите +"
        case .road: return "Держите iPhone ~1,3 м над покрытием, затем «Анализ»"
        case .room: return "Обойдите комнату по периметру, затем «Стоп»"
        }
    }
}

enum ScanStore {
    /// Documents/Scans/<дата>_<режим>/ — папка видна в приложении «Файлы».
    static func newFolder(_ tag: String) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let url = docs.appendingPathComponent("Scans", isDirectory: true)
            .appendingPathComponent("\(f.string(from: Date()))_\(tag)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

func metres(_ v: Float, digits: Int = 2) -> String {
    String(format: "%.\(digits)f м", v).replacingOccurrences(of: ".", with: ",")
}
