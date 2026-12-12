// The native file input owns keyboard focus, file selection and form submission.
for (const input of document.querySelectorAll('.upload input[type=file]')) {
    const picker = document.createElement('span');
    picker.className = 'picker';
    const description = document.createElement('span');
    description.setAttribute('aria-hidden', 'true');
    const choose = document.createElement('span');
    choose.textContent = input.getAttribute('aria-label');
    choose.setAttribute('aria-hidden', 'true');
    input.before(picker);
    picker.append(choose, description, input);

    const clear = document.createElement('button');
    clear.type = 'button';
    clear.className = 'clear-file';
    clear.textContent = '取消选择';
    input.closest('label').after(clear);
    function refresh() {
        const file = input.files[0];
        clear.hidden = !file;
        if (!file) {
            description.textContent = '未选择文件';
            return;
        }
        const size = file.size >= 1048576 ? (file.size / 1048576).toFixed(2) + ' MiB' : Math.ceil(file.size / 1024) + ' KiB';
        description.textContent = file.name + ' · ' + size;
    }
    clear.addEventListener('click', () => {
        input.value = '';
        input.dispatchEvent(new Event('change', { bubbles: true }));
        input.focus();
    });
    input.addEventListener('change', refresh);
    window.addEventListener('pageshow', refresh);
    refresh();
}

const publish = document.querySelector('.publish-grid');
if (publish) {
    const policy = publish.querySelector('.policy');
    const mode = publish.elements.namedItem('mode');
    const build = publish.elements.namedItem('build');
    const file = publish.elements.namedItem('package');
    const notes = publish.elements.namedItem('notes');
    const reviewed = publish.elements.namedItem('reviewed_build');
    const confirmation = publish.elements.namedItem('confirm_required');
    const threshold = policy.querySelector('#impact strong');
    const progress = policy.querySelector('.inspection');
    const submit = policy.querySelector('.action');
    let inspection = null;

    function updatePolicy() {
        const mandatory = mode.value === 'required';
        const target = file.files.length ? reviewed.value : (build.validity.valid ? build.value : '');
        const changed = !target || target !== policy.dataset.requiredBuild;
        threshold.textContent = target ? `低于构建 ${target} ` : '低于本次发布构建';
        submit.disabled = inspection !== null;
        reviewed.disabled = !mandatory || !reviewed.value;
        confirmation.checked = false;
        confirmation.disabled = !mandatory || !changed || submit.disabled;
        confirmation.required = !confirmation.disabled;
        confirmation.closest('label').hidden = confirmation.disabled;
    }

    // Inspect only a new mandatory upload. Publishing reopens the actual file and checks this build again.
    function inspectPackage() {
        if (inspection) {
            inspection.onloadend = null;
            inspection.abort();
            inspection = null;
        }
        reviewed.value = '';
        progress.hidden = true;
        if (mode.value === 'required' && file.files.length) {
            const data = new FormData();
            data.set('action', 'inspect_package');
            data.set('csrf', publish.elements.namedItem('csrf').value);
            data.set('package', file.files[0]);
            progress.hidden = false;
            progress.textContent = '正在读取所选安装包的构建号…';
            const request = new XMLHttpRequest();
            inspection = request;
            request.open('POST', 'admin.php');
            request.responseType = 'json';
            request.timeout = 30000;
            request.onloadend = () => {
                inspection = null;
                const number = request.response?.build;
                if (request.status === 200 && Number.isInteger(number) && number > 0) {
                    reviewed.value = String(number);
                    progress.hidden = true;
                } else {
                    progress.textContent = '未能预读构建号。请核对所选安装包，发布时将以包内构建号为准。';
                }
                updatePolicy();
            };
            request.send(data);
        }
        updatePolicy();
    }

    for (const radio of policy.querySelectorAll('input[type=radio]')) {
        radio.addEventListener('change', inspectPackage);
    }
    build.addEventListener('input', updatePolicy);
    // A validation-error page can have a typed draft as its defaultValue.
    const onlineNotes = notes.hasAttribute('data-online') ? notes.defaultValue : '';
    let cleared = false;
    notes.addEventListener('input', () => { cleared = false; });
    file.addEventListener('change', () => {
        if (file.files.length && onlineNotes && notes.value === onlineNotes) {
            notes.value = '';
            cleared = true;
        } else if (!file.files.length) {
            if (cleared && !notes.value) notes.value = onlineNotes;
            cleared = false;
        }
        inspectPackage();
    });
    window.addEventListener('pageshow', inspectPackage);
    inspectPackage();
}
