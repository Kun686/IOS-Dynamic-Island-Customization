function fileSize(bytes) {
    return bytes >= 1048576 ? (bytes / 1048576).toFixed(2) + ' MiB' : Math.ceil(bytes / 1024) + ' KiB';
}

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
        description.textContent = file.name + ' · ' + fileSize(file.size);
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

for (const copy of document.querySelectorAll('.copy-url')) {
    copy.hidden = false;
    copy.addEventListener('click', async () => {
        const link = copy.closest('.online-link').querySelector('code');
        try {
            await navigator.clipboard.writeText(link.textContent);
            copy.textContent = '已复制';
        } catch {
            const range = document.createRange();
            range.selectNodeContents(link);
            window.getSelection().removeAllRanges();
            window.getSelection().addRange(range);
            copy.textContent = '请手动复制';
        }
    });
}

const publish = document.querySelector('.publish-grid');
if (publish) {
    const policy = publish.querySelector('.policy');
    const mode = publish.elements.namedItem('mode');
    const build = publish.elements.namedItem('build');
    const file = publish.elements.namedItem('package');
    const reviewed = publish.elements.namedItem('reviewed_build');
    const digest = publish.elements.namedItem('reviewed_sha');
    const notes = publish.elements.namedItem('notes');
    const online = publish.dataset.onlineBuild;
    const initialNotes = notes.defaultValue;
    // A returned form can contain the administrator's new draft. Never clear that draft.
    const hasOriginal = !publish.elements.namedItem('expect_package') && build.defaultValue === online;
    let cleared = false;
    const confirmation = publish.elements.namedItem('confirm_required');
    const threshold = policy.querySelector('#impact strong');
    const progress = publish.querySelector('.inspection');
    const submit = policy.querySelector('.action');
    let inspection = null;
    const metadata = ['version', 'build', 'downloadURL', 'sha256'].map(name => publish.elements.namedItem(name));
    let beforeUpload = null;

    function updatePolicy() {
        const mandatory = mode.value === 'required';
        const target = file.files.length ? reviewed.value : (build.validity.valid ? build.value : '');
        const changed = !target || target !== policy.dataset.requiredBuild;
        threshold.textContent = target ? `低于构建 ${target} ` : '低于本次发布构建';
        submit.disabled = inspection !== null;
        reviewed.disabled = !reviewed.value;
        digest.disabled = !digest.value;
        const newBuild = file.files.length && !target ? true : target !== online || !online;
        notes.required = newBuild;
        if (newBuild && hasOriginal && notes.value === initialNotes) {
            notes.value = '';
            cleared = true;
        } else if (!newBuild && cleared && !notes.value) {
            notes.value = initialNotes;
            cleared = false;
        }
        confirmation.checked = false;
        confirmation.disabled = !mandatory || !changed || submit.disabled;
        confirmation.required = !confirmation.disabled;
        confirmation.closest('label').hidden = confirmation.disabled;
    }

    // Publishing reads the actual file again and verifies its build and digest under the write lock.
    function inspectPackage() {
        if (inspection) {
            inspection.onloadend = null;
            inspection.abort();
            inspection = null;
        }
        reviewed.value = '';
        digest.value = '';
        progress.hidden = true;
        if (!beforeUpload && file.files.length) beforeUpload = metadata.map(input => input.value);
        if (beforeUpload) {
            metadata.forEach((input, index) => {
                input.value = file.files.length ? '' : beforeUpload[index];
                input.readOnly = !!file.files.length;
            });
            if (!file.files.length) beforeUpload = null;
        }
        if (file.files.length) {
            const data = new FormData();
            data.set('action', 'inspect_package');
            data.set('csrf', publish.elements.namedItem('csrf').value);
            data.set('package', file.files[0]);
            progress.hidden = false;
            progress.textContent = '正在核对安装包并生成下载地址…';
            const request = new XMLHttpRequest();
            inspection = request;
            request.open('POST', 'admin.php');
            request.responseType = 'json';
            request.timeout = 30000;
            request.onloadend = () => {
                inspection = null;
                const item = request.response;
                if (request.status === 200 && Number.isInteger(item?.build) && item.build > 0 && item.sha256) {
                    metadata.forEach(input => { input.value = item[input.name]; });
                    reviewed.value = String(item.build);
                    digest.value = item.sha256;
                    progress.textContent = item.version + ' · 构建 ' + item.build + ' · ' +
                        fileSize(item.bytes) + '\n发布后可下载\n' + item.downloadURL;
                } else if (request.status === 422 && typeof item?.error === 'string') {
                    progress.textContent = item.error;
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
        radio.addEventListener('change', updatePolicy);
    }
    build.addEventListener('input', updatePolicy);
    file.addEventListener('change', inspectPackage);
    window.addEventListener('pageshow', event => { if (event.persisted) inspectPackage(); });
    inspectPackage();
}
