import Foundation

enum Lang: String, CaseIterable {
    case en, ru, es, pt

    var title: String {
        switch self {
        case .en: return "English"
        case .ru: return "Русский"
        case .es: return "Español"
        case .pt: return "Português"
        }
    }

    static var system: Lang {
        for id in Locale.preferredLanguages { if let l = Lang(rawValue: String(id.prefix(2)).lowercased()) { return l } }
        return .en
    }
}

enum UiLang {
    private static let value = Atomic(Lang(rawValue: Config.shared.language ?? "") ?? Lang.system)
    static var current: Lang { value.value }
    static func set(_ l: Lang) {
        value.value = l
        Config.shared.setLanguage(l.rawValue)
    }
}

func T(_ key: S, _ args: String...) -> String { format(UiLang.current, key, args) }
func T(_ lang: Lang, _ key: S, _ args: String...) -> String { format(lang, key, args) }

private func format(_ lang: Lang, _ key: S, _ args: [String]) -> String {
    let all = strings[key]!
    var s = lang == .en ? all.0 : lang == .ru ? all.1 : lang == .es ? all.2 : all.3
    for (i, a) in args.enumerated() { s = s.replacingOccurrences(of: "{\(i)}", with: a) }
    return s
}

enum S: CaseIterable {
    case chooseLanguage, next, cancel, later
    case permissionsTitle, permissionsText, permGranted, permMissing, permOpenScreen, permOpenAccess, permRestart
    case installedTitle, codeTitle, codeText, wolTitle, wolWifi, wolText, wolNone
    case newCodeAskTitle, newCodeAsk, newCodeChange, newCodeFailed, newCodeTitle, newCodeText
    case portTitle, portText, portNote, portSave, portBusyTitle, portBusy, portFailed, portDone
    case uninstallAskTitle, uninstallAsk, uninstallDo
    case trayConnected, trayWaiting, trayPermissions, trayCode, trayWol, traySend, trayKick, trayNewCode, trayPort, trayForbidLock, trayLogin, trayLanguage, trayUninstall, trayQuit
    case noteConnected, noteDisconnected, noteFile
    case sendFailedTitle, sendFolder, sendNotFound, sendCantOpen, sendNoPhone, sendPhoneGone, sendIncomplete, sendCancelled
    case phoneDefaultName, byeOther, byeCodeChanged, byeKicked, byeQuit, byeCapture, byeNoPermission, byeSleep, byeRestart, byeShutdown, powerDenied
    case lockReleased, lockForbidden, lockFailed, lockNoAccess
    case upNoSpace, upCantCreate, upWriteError, upTooMuch, upIncomplete, upCantSave, upDefaultName
    case lockTitle, lockSubtitle, lockPlaceholder, lockUnavailable, lockTooMany, lockWrong, lockHint
}

private let strings: [S: (String, String, String, String)] = {
    var t: [S: (String, String, String, String)] = [:]
    func add(_ k: S, _ en: String, _ ru: String, _ es: String, _ pt: String) { t[k] = (en, ru, es, pt) }

    add(.chooseLanguage, "Choose your language", "Выберите язык", "Seleccione el idioma", "Escolha o idioma")
    add(.next, "Continue", "Продолжить", "Continuar", "Continuar")
    add(.cancel, "Cancel", "Отмена", "Cancelar", "Cancelar")
    add(.later, "Close", "Закрыть", "Cerrar", "Fechar")

    add(.permissionsTitle, "A/Part needs two permissions", "A/Part нужны два разрешения", "A/Part necesita dos permisos", "O A/Part precisa de duas permissões")
    add(.permissionsText,
        "{0} Screen recording: the phone receives the picture of the screen.\n{1} Accessibility: the phone controls the mouse and the keyboard.\n\nTurn on A/Part in both lists of System Settings, then restart A/Part.",
        "{0} Запись экрана: телефон получает изображение экрана.\n{1} Универсальный доступ: телефон управляет мышью и клавиатурой.\n\nВключите A/Part в обоих списках Системных настроек, затем перезапустите A/Part.",
        "{0} Grabación de pantalla: el teléfono recibe la imagen de la pantalla.\n{1} Accesibilidad: el teléfono controla el ratón y el teclado.\n\nActive A/Part en ambas listas de Ajustes del Sistema y reinicie A/Part.",
        "{0} Gravação da tela: o celular recebe a imagem da tela.\n{1} Acessibilidade: o celular controla o mouse e o teclado.\n\nAtive o A/Part nas duas listas dos Ajustes do Sistema e reinicie o A/Part.")
    add(.permGranted, "✓", "✓", "✓", "✓")
    add(.permMissing, "✗", "✗", "✗", "✗")
    add(.permOpenScreen, "Open “Screen recording”", "Открыть «Запись экрана»", "Abrir «Grabación de pantalla»", "Abrir “Gravação da tela”")
    add(.permOpenAccess, "Open “Accessibility”", "Открыть «Универсальный доступ»", "Abrir «Accesibilidad»", "Abrir “Acessibilidade”")
    add(.permRestart, "Restart A/Part", "Перезапустить A/Part", "Reiniciar A/Part", "Reiniciar o A/Part")

    add(.installedTitle, "A/Part is ready", "A/Part готов к работе", "A/Part está listo", "O A/Part está pronto")
    add(.codeTitle, "Connection code", "Код подключения", "Código de conexión", "Código de conexão")
    add(.codeText,
        "Port: {0} (TCP)\nIP address of this Mac: {1}\n\nIn the A/Part app on the phone, tap “Add a computer” and enter the address, the port and the code. The code has been copied to the clipboard and is always available in the menu of the A/Part icon.",
        "Порт: {0} (TCP)\nIP-адрес этого Mac: {1}\n\nВ приложении A/Part на телефоне нажмите «Добавить компьютер» и укажите адрес, порт и код. Код скопирован в буфер обмена и всегда доступен в меню значка A/Part.",
        "Puerto: {0} (TCP)\nDirección IP de este Mac: {1}\n\nEn la aplicación A/Part del teléfono, toque «Añadir un equipo» e introduzca la dirección, el puerto y el código. El código se ha copiado al portapapeles y siempre está disponible en el menú del icono de A/Part.",
        "Porta: {0} (TCP)\nEndereço IP deste Mac: {1}\n\nNo aplicativo A/Part do celular, toque em “Adicionar um computador” e informe o endereço, a porta e o código. O código foi copiado para a área de transferência e está sempre disponível no menu do ícone do A/Part.")
    add(.wolTitle, "Network adapters of this Mac", "Сетевые карты этого Mac", "Adaptadores de red de este Mac", "Adaptadores de rede deste Mac")
    add(.wolWifi, "  (Wi-Fi: waking is less reliable)", "  (Wi-Fi: пробуждение менее надёжно)", "  (Wi-Fi: la activación es menos fiable)", "  (Wi-Fi: a ativação é menos confiável)")
    add(.wolNone, "No network adapter was found.", "Сетевые карты не найдены.", "No se encontró ningún adaptador de red.", "Nenhum adaptador de rede foi encontrado.")
    add(.wolText,
        "The phone obtains the MAC address automatically after the first connection.\n\nA Mac can be woken over the network only from sleep, not after it is shut down. Turn on “Wake for network access” in System Settings (Energy, or Battery → Options).\n\nTo connect from outside, forward TCP and UDP port {1} on the router to {0}.",
        "Телефон получает MAC-адрес автоматически после первого подключения.\n\nРазбудить Mac по сети можно только из режима сна, но не после выключения. Включите «Выходить из режима сна для доступа к сети» в Системных настройках («Энергия» или «Аккумулятор» → «Параметры»).\n\nДля подключения извне пробросьте на роутере порт {1} (TCP и UDP) на {0}.",
        "El teléfono obtiene la dirección MAC automáticamente tras la primera conexión.\n\nUn Mac solo puede activarse por la red desde el reposo, no después de apagarlo. Active «Activar para acceso a la red» en Ajustes del Sistema (Energía, o Batería → Opciones).\n\nPara conectarse desde fuera, redirija en el router el puerto {1} (TCP y UDP) a {0}.",
        "O celular obtém o endereço MAC automaticamente após a primeira conexão.\n\nUm Mac só pode ser ativado pela rede quando está em repouso, não depois de desligado. Ative “Despertar para acesso à rede” nos Ajustes do Sistema (Energia, ou Bateria → Opções).\n\nPara conectar de fora, redirecione no roteador a porta {1} (TCP e UDP) para {0}.")

    add(.newCodeAskTitle, "Create a new connection code?", "Создать новый код подключения?", "¿Desea crear un nuevo código de conexión?", "Criar um novo código de conexão?")
    add(.newCodeAsk, "The current code will stop working and the connected phone will be disconnected.", "Текущий код перестанет действовать, подключённый телефон будет отключён.",
        "El código actual dejará de funcionar y se desconectará el teléfono conectado.", "O código atual deixará de funcionar e o celular conectado será desconectado.")
    add(.newCodeChange, "Create", "Создать", "Crear", "Criar")
    add(.newCodeFailed, "The code could not be changed.", "Не удалось сменить код.", "No se pudo cambiar el código.", "Não foi possível alterar o código.")
    add(.newCodeTitle, "New connection code", "Новый код подключения", "Nuevo código de conexión", "Novo código de conexão")
    add(.newCodeText, "The code has been copied to the clipboard.", "Код скопирован в буфер обмена.", "El código se ha copiado al portapapeles.", "O código foi copiado para a área de transferência.")

    add(.portTitle, "Port for connections", "Порт для подключений", "Puerto para las conexiones", "Porta para conexões")
    add(.portText, "Enter a number from {0} to {1}. The default port is {2}.", "Введите число от {0} до {1}. Порт по умолчанию: {2}.",
        "Introduzca un número del {0} al {1}. El puerto predeterminado es {2}.", "Digite um número de {0} a {1}. A porta padrão é {2}.")
    add(.portNote,
        "After that, enter the new port in the A/Part app on the phone: ⋯ → Edit. If the router forwards ports to this Mac, change them there as well.",
        "После этого укажите новый порт в приложении A/Part на телефоне: «⋯» → «Изменить». Если на роутере настроен проброс портов на этот Mac, измените порт и там.",
        "Después, introduzca el nuevo puerto en la aplicación A/Part del teléfono: ⋯ → Editar. Si el router redirige puertos a este Mac, cámbielos también allí.",
        "Depois, digite a nova porta no aplicativo A/Part do celular: ⋯ → Editar. Se o roteador redireciona portas para este Mac, altere-as lá também.")
    add(.portSave, "Save", "Сохранить", "Guardar", "Salvar")
    add(.portBusyTitle, "Port {0} is not available", "Порт {0} недоступен", "El puerto {0} no está disponible", "A porta {0} não está disponível")
    add(.portBusy, "It is used by another program or by macOS. Choose another port.", "Он занят другой программой или самой macOS. Выберите другой порт.",
        "Lo usa otro programa o el propio macOS. Elija otro puerto.", "Ela está em uso por outro programa ou pelo próprio macOS. Escolha outra porta.")
    add(.portFailed, "The port could not be changed.", "Не удалось сменить порт.", "No se pudo cambiar el puerto.", "Não foi possível alterar a porta.")
    add(.portDone, "A/Part now uses port {0}", "A/Part теперь использует порт {0}", "A/Part ahora usa el puerto {0}", "O A/Part agora usa a porta {0}")

    add(.uninstallAskTitle, "Remove A/Part from this Mac?", "Удалить A/Part с этого Mac?", "¿Desea desinstalar A/Part de este Mac?", "Remover o A/Part deste Mac?")
    add(.uninstallAsk, "The connection code and the settings will be deleted, and the program will be moved to the Trash.", "Код подключения и настройки будут удалены, программа переместится в Корзину.",
        "Se eliminarán el código de conexión y los ajustes, y el programa se moverá a la Papelera.", "O código de conexão e os ajustes serão excluídos, e o programa será movido para o Lixo.")
    add(.uninstallDo, "Remove", "Удалить", "Desinstalar", "Remover")

    add(.trayConnected, "Connected: {0} ({1})", "Подключено: {0} ({1})", "Conectado: {0} ({1})", "Conectado: {0} ({1})")
    add(.trayWaiting, "Waiting for a connection, port {0}", "Ожидание подключения, порт {0}", "Esperando conexión, puerto {0}", "Aguardando conexão, porta {0}")
    add(.trayPermissions, "Permissions…", "Разрешения…", "Permisos…", "Permissões…")
    add(.trayCode, "Connection code…", "Код подключения…", "Código de conexión…", "Código de conexão…")
    add(.trayWol, "Wake-on-LAN details…", "Данные для Wake-on-LAN…", "Datos de Wake-on-LAN…", "Dados de Wake-on-LAN…")
    add(.traySend, "Send files to the phone…", "Отправить файлы на телефон…", "Enviar archivos al teléfono…", "Enviar arquivos para o celular…")
    add(.trayKick, "Disconnect the phone", "Отключить телефон", "Desconectar el teléfono", "Desconectar o celular")
    add(.trayNewCode, "Change the connection code…", "Сменить код подключения…", "Cambiar el código de conexión…", "Alterar o código de conexão…")
    add(.trayPort, "Change the port…", "Сменить порт…", "Cambiar el puerto…", "Alterar a porta…")
    add(.trayForbidLock, "Do not allow locking the screen", "Не разрешать блокировать экран", "No permitir bloquear la pantalla", "Não permitir bloquear a tela")
    add(.trayLogin, "Open at login", "Запускать при входе", "Abrir al iniciar sesión", "Abrir ao iniciar a sessão")
    add(.trayLanguage, "Language", "Язык", "Idioma", "Idioma")
    add(.trayUninstall, "Remove A/Part…", "Удалить A/Part…", "Desinstalar A/Part…", "Remover o A/Part…")
    add(.trayQuit, "Quit A/Part", "Завершить A/Part", "Salir de A/Part", "Encerrar o A/Part")

    add(.noteConnected, "{0} connected\nAddress: {1}", "Подключилось устройство: {0}\nАдрес: {1}", "Se ha conectado {0}\nDirección: {1}", "{0} conectado\nEndereço: {1}")
    add(.noteDisconnected, "The phone has disconnected", "Телефон отключился", "El teléfono se ha desconectado", "O celular foi desconectado")
    add(.noteFile, "File received: {0}\nSaved to the desktop.", "Получен файл: {0}\nСохранён на рабочем столе.", "Archivo recibido: {0}\nGuardado en el escritorio.", "Arquivo recebido: {0}\nSalvo na mesa.")

    add(.sendFailedTitle, "“{0}” was not sent", "Файл «{0}» не отправлен", "No se envió «{0}»", "“{0}” não foi enviado")
    add(.sendFolder, "Folders cannot be sent. Create an archive and send it instead.", "Папки не отправляются. Создайте архив и отправьте его.",
        "No se pueden enviar carpetas. Cree un archivo comprimido y envíelo.", "Não é possível enviar pastas. Crie um arquivo compactado e envie-o.")
    add(.sendNotFound, "The file was not found.", "Файл не найден.", "No se encontró el archivo.", "O arquivo não foi encontrado.")
    add(.sendCantOpen, "The file cannot be opened: {0}", "Не удалось открыть файл: {0}", "No se puede abrir el archivo: {0}", "Não foi possível abrir o arquivo: {0}")
    add(.sendNoPhone, "No phone is connected to A/Part.", "К A/Part не подключён телефон.", "No hay ningún teléfono conectado a A/Part.", "Nenhum celular está conectado ao A/Part.")
    add(.sendPhoneGone, "The phone disconnected during the transfer.", "Телефон отключился во время передачи.", "El teléfono se desconectó durante la transferencia.", "O celular foi desconectado durante a transferência.")
    add(.sendIncomplete, "The file could not be read completely.", "Файл прочитан не полностью.", "No se pudo leer el archivo completo.", "Não foi possível ler o arquivo por completo.")
    add(.sendCancelled, "Cancelled on the phone.", "Отменено на телефоне.", "Cancelado en el teléfono.", "Cancelado no celular.")

    add(.phoneDefaultName, "Phone", "Телефон", "Teléfono", "Celular")
    add(.byeOther, "Another device has connected", "Подключилось другое устройство", "Se ha conectado otro dispositivo", "Outro dispositivo se conectou")
    add(.byeCodeChanged, "The connection code was changed on the computer", "Код подключения изменён на компьютере", "El código de conexión se ha cambiado en el equipo", "O código de conexão foi alterado no computador")
    add(.byeKicked, "Disconnected from the computer", "Отключено с компьютера", "Desconectado desde el equipo", "Desconectado pelo computador")
    add(.byeQuit, "A/Part was closed on the computer", "A/Part завершён на компьютере", "A/Part se cerró en el equipo", "O A/Part foi encerrado no computador")
    add(.byeCapture, "Screen capture error on the computer", "Ошибка захвата экрана на компьютере", "Error de captura de pantalla en el equipo", "Erro na captura de tela do computador")
    add(.byeNoPermission, "A/Part is not allowed to record the screen of the Mac. Turn it on in System Settings → Privacy & Security → Screen recording, then restart A/Part.",
        "На Mac программе A/Part не разрешена запись экрана. Включите её: Системные настройки → Конфиденциальность и безопасность → Запись экрана, затем перезапустите A/Part.",
        "A/Part no tiene permiso para grabar la pantalla del Mac. Actívelo en Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla y reinicie A/Part.",
        "O A/Part não tem permissão para gravar a tela do Mac. Ative-a em Ajustes do Sistema → Privacidade e Segurança → Gravação da Tela e reinicie o A/Part.")
    add(.byeSleep, "The computer is going to sleep", "Компьютер переходит в спящий режим", "El equipo está entrando en suspensión", "O computador está entrando em suspensão")
    add(.byeRestart, "The computer is restarting", "Компьютер перезагружается", "El equipo se está reiniciando", "O computador está reiniciando")
    add(.byeShutdown, "The computer is shutting down", "Компьютер выключается", "El equipo se está apagando", "O computador está desligando")
    add(.powerDenied, "The Mac did not accept the command. Allow A/Part to control System Events: System Settings → Privacy & Security → Automation.",
        "Mac не выполнил команду. Разрешите A/Part управлять System Events: Системные настройки → Конфиденциальность и безопасность → Автоматизация.",
        "El Mac no aceptó la orden. Permita que A/Part controle System Events: Ajustes del Sistema → Privacidad y seguridad → Automatización.",
        "O Mac não aceitou o comando. Permita que o A/Part controle o System Events: Ajustes do Sistema → Privacidade e Segurança → Automação.")

    add(.lockReleased, "The screen lock was released on the computer with the connection code.", "Блокировка экрана снята на компьютере вводом кода подключения.",
        "El bloqueo de pantalla se quitó en el equipo con el código de conexión.", "O bloqueio de tela foi removido no computador com o código de conexão.")
    add(.lockForbidden, "Locking the screen is not allowed on this computer. It can be allowed in the menu of the A/Part icon.", "На этом компьютере запрещено блокировать экран. Разрешить можно в меню значка A/Part.", "En este equipo no se permite bloquear la pantalla. Se puede permitir en el menú del icono de A/Part.", "Neste computador não é permitido bloquear a tela. É possível permitir no menu do ícone do A/Part.")
    add(.lockFailed, "The screen lock was not enabled: {0}", "Блокировка экрана не включилась: {0}", "No se activó el bloqueo de pantalla: {0}", "O bloqueio de tela não foi ativado: {0}")
    add(.lockNoAccess, "allow A/Part in System Settings → Privacy & Security → Accessibility on the Mac", "разрешите A/Part на Mac: Системные настройки → Конфиденциальность и безопасность → Универсальный доступ",
        "permita A/Part en Ajustes del Sistema → Privacidad y seguridad → Accesibilidad del Mac", "permita o A/Part em Ajustes do Sistema → Privacidade e Segurança → Acessibilidade no Mac")

    add(.upNoSpace, "There is not enough disk space on the computer.", "На диске компьютера недостаточно места.", "No hay espacio suficiente en el disco del equipo.", "Não há espaço suficiente no disco do computador.")
    add(.upCantCreate, "The file could not be created on the computer: {0}", "Не удалось создать файл на компьютере: {0}", "No se pudo crear el archivo en el equipo: {0}", "Não foi possível criar o arquivo no computador: {0}")
    add(.upWriteError, "Write error on the computer: {0}", "Ошибка записи на компьютере: {0}", "Error de escritura en el equipo: {0}", "Erro de gravação no computador: {0}")
    add(.upTooMuch, "more data received than announced", "получено больше данных, чем заявлено", "se recibieron más datos de los anunciados", "foram recebidos mais dados do que o informado")
    add(.upIncomplete, "The file was not received completely.", "Файл получен не полностью.", "El archivo no se recibió completo.", "O arquivo não foi recebido por completo.")
    add(.upCantSave, "The file could not be saved: {0}", "Не удалось сохранить файл: {0}", "No se pudo guardar el archivo: {0}", "Não foi possível salvar o arquivo: {0}")
    add(.upDefaultName, "file from phone", "файл с телефона", "archivo del teléfono", "arquivo do celular")

    add(.lockTitle, "Screen locked", "Экран заблокирован", "Pantalla bloqueada", "Tela bloqueada")
    add(.lockSubtitle, "This computer is being used remotely", "Выполняется удалённое подключение к компьютеру", "Este equipo se está utilizando de forma remota", "Este computador está em uso remotamente")
    add(.lockPlaceholder, "Connection code", "Код подключения", "Código de conexión", "Código de conexão")
    add(.lockUnavailable, "Input is temporarily unavailable", "Ввод временно недоступен", "Entrada no disponible temporalmente", "Entrada temporariamente indisponível")
    add(.lockTooMany, "Too many incorrect attempts. Try again in {0} s", "Слишком много неверных попыток. Повторите через {0} с", "Demasiados intentos incorrectos. Vuelva a intentarlo en {0} s", "Muitas tentativas incorretas. Tente novamente em {0} s")
    add(.lockWrong, "Incorrect code", "Неверный код", "Código incorrecto", "Código incorreto")
    add(.lockHint, "Enter the A/Part code on the keyboard to unlock", "Чтобы снять блокировку, введите код A/Part с клавиатуры", "Introduzca el código de A/Part con el teclado para desbloquear", "Digite o código do A/Part no teclado para desbloquear")
    return t
}()
