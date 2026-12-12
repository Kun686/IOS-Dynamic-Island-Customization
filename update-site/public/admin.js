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
        refresh();
        input.focus();
    });
    input.addEventListener('change', refresh);
    window.addEventListener('pageshow', refresh);
    refresh();
}
