package androidx.preference

import android.content.Context

open class Preference(val context: Context) {
    var key: String? = null
    var title: CharSequence? = null
    var summary: CharSequence? = null
    var isEnabled: Boolean = true
    var isVisible: Boolean = true
    private var defaultValue: Any? = null
    private var changeListener: OnPreferenceChangeListener? = null

    fun setDefaultValue(defaultValue: Any?) {
        this.defaultValue = defaultValue
    }

    fun setOnPreferenceChangeListener(listener: OnPreferenceChangeListener?) {
        this.changeListener = listener
    }

    fun interface OnPreferenceChangeListener {
        fun onPreferenceChange(preference: Preference, newValue: Any?): Boolean
    }
}

open class TwoStatePreference(context: Context) : Preference(context) {
    var isChecked: Boolean = false
}

open class SwitchPreferenceCompat(context: Context) : TwoStatePreference(context)
open class CheckBoxPreference(context: Context) : TwoStatePreference(context)

open class EditTextPreference(context: Context) : Preference(context) {
    var text: String? = null
    var dialogTitle: CharSequence? = null
    var dialogMessage: CharSequence? = null
}

open class ListPreference(context: Context) : Preference(context) {
    var entries: Array<CharSequence>? = null
    var entryValues: Array<CharSequence>? = null
    var value: String? = null
}

open class MultiSelectListPreference(context: Context) : Preference(context) {
    var entries: Array<CharSequence>? = null
    var entryValues: Array<CharSequence>? = null
    var values: Set<String> = emptySet()
}

open class PreferenceScreen(context: Context) : Preference(context) {
    val preferences: MutableList<Preference> = mutableListOf()

    fun addPreference(preference: Preference): Boolean = preferences.add(preference)
}
