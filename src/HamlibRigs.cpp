#include "HamlibRigs.h"

#include <hamlib/rig.h>

#include <algorithm>

#include <dlfcn.h>

namespace {

int collectRig(const struct rig_caps *caps, rig_ptr_t data)
{
    auto *rigs = static_cast<QList<RigInfo> *>(data);
    rigs->append({static_cast<int>(caps->rig_model),
                  QStringLiteral("%1 %2").arg(QString::fromUtf8(caps->mfg_name),
                                               QString::fromUtf8(caps->model_name))});
    return 1; // non-zero: keep iterating
}

QList<RigInfo> loadRigs()
{
    // Hamlib logs a line per backend as it loads them; mute that flood,
    // then restore the trace level HamlibLog::install() set at startup so
    // actual rig sessions afterwards are still captured in the Hamlib Log
    // window.
    rig_set_debug(RIG_DEBUG_NONE);
    rig_load_all_backends();
    rig_set_debug(RIG_DEBUG_TRACE);

    QList<RigInfo> rigs;
    rig_list_foreach(collectRig, &rigs);

    std::sort(rigs.begin(), rigs.end(), [](const RigInfo &a, const RigInfo &b) {
        return a.label.localeAwareCompare(b.label) < 0;
    });
    return rigs;
}

// Maps one of the Settings dialog's handshake combo box choices to the
// value Hamlib's "serial_handshake" config token expects, or returns null
// if left on "Default".
const char *handshakeConfValue(const QString &handshake)
{
    if (handshake == QStringLiteral("None"))
        return "None";
    if (handshake == QStringLiteral("XON/XOFF"))
        return "XONXOFF";
    if (handshake == QStringLiteral("Hardware"))
        return "Hardware";
    return nullptr;
}

// Sets one of Hamlib's named config parameters. This goes through
// rig_set_conf() rather than writing rig->state.rigport directly because
// the layout of struct rig_state changed in Hamlib 4.6 (rigport moved and
// its old slot became rigport_deprecated). A binary built against 4.5
// headers but run with a 4.6 library would otherwise write the settings
// into the dead field, and Hamlib would silently open its default port.
bool setRigConf(RIG *rig, const char *name, const QByteArray &value, QString *errorMessage)
{
    const auto token = rig_token_lookup(rig, name);
    const int retcode = rig_set_conf(rig, token, value.constData());
    if (retcode != RIG_OK) {
        *errorMessage = QStringLiteral("Could not set %1 to \"%2\": %3")
                             .arg(QString::fromUtf8(name), QString::fromUtf8(value),
                                  QString::fromUtf8(rigerror2(retcode)).trimmed());
        return false;
    }
    return true;
}

// Initializes and opens a rig, applying the given connection parameters. On
// failure, returns null and fills *errorMessage; the caller owns the
// returned RIG on success and must rig_close()+rig_cleanup() it.
RIG *openRig(const RigConnectionParams &params, QString *errorMessage)
{
    RIG *rig = rig_init(params.model);
    if (!rig) {
        *errorMessage = QStringLiteral("Could not initialize this rig model.");
        return nullptr;
    }

    bool ok = true;
    const QByteArray port = params.port.trimmed().toUtf8();
    if (ok && !port.isEmpty())
        ok = setRigConf(rig, "rig_pathname", port, errorMessage);

    bool numOk = false;
    const int baud = params.baudRate.toInt(&numOk);
    if (ok && numOk)
        ok = setRigConf(rig, "serial_speed", QByteArray::number(baud), errorMessage);

    const int dataBits = params.dataBits.toInt(&numOk);
    if (ok && numOk)
        ok = setRigConf(rig, "data_bits", QByteArray::number(dataBits), errorMessage);

    const int stopBits = params.stopBits.toInt(&numOk);
    if (ok && numOk)
        ok = setRigConf(rig, "stop_bits", QByteArray::number(stopBits), errorMessage);

    const char *handshake = handshakeConfValue(params.handshake);
    if (ok && handshake)
        ok = setRigConf(rig, "serial_handshake", QByteArray(handshake), errorMessage);

    if (!ok) {
        rig_cleanup(rig);
        return nullptr;
    }

    const int retcode = rig_open(rig);
    if (retcode != RIG_OK) {
        *errorMessage = QStringLiteral("Connection failed: %1")
                             .arg(QString::fromUtf8(rigerror2(retcode)).trimmed());
        rig_cleanup(rig);
        return nullptr;
    }
    return rig;
}

} // namespace

const QList<RigInfo> &hamlibAvailableRigs()
{
    static const QList<RigInfo> rigs = loadRigs();
    return rigs;
}

QString hamlibVersionString()
{
    return QString::fromUtf8(hamlib_version2);
}

QString hamlibLibraryPath()
{
    Dl_info info;
    if (dladdr(reinterpret_cast<void *>(&rig_init), &info) && info.dli_fname)
        return QString::fromUtf8(info.dli_fname);
    return QStringLiteral("(unknown)");
}

RigConnectionResult connectAndQueryRig(const RigConnectionParams &params)
{
    RigConnectionResult result;

    RIG *rig = openRig(params, &result.message);
    if (!rig)
        return result;

    freq_t freq = 0;
    int retcode = rig_get_freq(rig, RIG_VFO_CURR, &freq);
    if (retcode != RIG_OK) {
        result.message = QStringLiteral("Connected, but could not read frequency: %1")
                              .arg(QString::fromUtf8(rigerror2(retcode)).trimmed());
        rig_close(rig);
        rig_cleanup(rig);
        return result;
    }

    rmode_t mode = RIG_MODE_NONE;
    pbwidth_t width = 0;
    const int modeRetcode = rig_get_mode(rig, RIG_VFO_CURR, &mode, &width);

    rig_close(rig);
    rig_cleanup(rig);

    QString modeText = QStringLiteral("unknown mode");
    if (modeRetcode == RIG_OK && mode != RIG_MODE_NONE) {
        modeText = QString::fromUtf8(rig_strrmode(mode));
        if (width > 0)
            modeText += QStringLiteral(" (%1 Hz)").arg(width);
    }

    result.success = true;
    result.message = QStringLiteral("%1 MHz  %2").arg(QString::number(freq / 1.0e6, 'f', 6), modeText);
    return result;
}

QString setRigPtt(const RigConnectionParams &params, bool on)
{
    QString errorMessage;
    RIG *rig = openRig(params, &errorMessage);
    if (!rig)
        return errorMessage;

    const int retcode = rig_set_ptt(rig, RIG_VFO_CURR, on ? RIG_PTT_ON : RIG_PTT_OFF);
    rig_close(rig);
    rig_cleanup(rig);

    if (retcode != RIG_OK) {
        return QStringLiteral("PTT %1 failed: %2")
            .arg(on ? QStringLiteral("on") : QStringLiteral("off"),
                 QString::fromUtf8(rigerror2(retcode)).trimmed());
    }
    return {};
}

QString setRigFrequency(const RigConnectionParams &params, double freqHz)
{
    QString errorMessage;
    RIG *rig = openRig(params, &errorMessage);
    if (!rig)
        return errorMessage;

    const int retcode = rig_set_freq(rig, RIG_VFO_CURR, freqHz);
    rig_close(rig);
    rig_cleanup(rig);

    if (retcode != RIG_OK) {
        return QStringLiteral("Set frequency failed: %1")
            .arg(QString::fromUtf8(rigerror2(retcode)).trimmed());
    }
    return {};
}
