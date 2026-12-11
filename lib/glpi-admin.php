<?php
/**
 * GLPI 11/12 provisioning bridge. Run as the PHP-FPM user.
 * Usage: php glpi-admin.php /absolute/glpi/path MODE < private-payload.json
 * Passwords are read from stdin and never passed to an external command.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
declare(strict_types=1);

if (PHP_SAPI !== 'cli') {
    http_response_code(404);
    exit(1);
}

/** Only controlled messages cross the provisioning boundary. */
function provisionFail(string $message): never
{
    throw new RuntimeException($message);
}

function requiredString(array $data, string $name): string
{
    if (!isset($data[$name]) || !is_string($data[$name]) || $data[$name] === '') {
        provisionFail('Campo obrigatório ausente: ' . $name . '.');
    }
    return $data[$name];
}

try {
    $root = $argv[1] ?? '';
    $mode = $argv[2] ?? '';
    if (!is_string($root) || !str_starts_with($root, '/') || realpath($root) !== $root) {
        provisionFail('O diretório GLPI precisa ser absoluto e canônico.');
    }
    if (!in_array($mode, ['install', 'requirements', 'harden', 'verify'], true)) {
        provisionFail('Modo de administração inválido.');
    }
    // requirements/verify are also called directly from an interactive shell.
    // Do not wait for an EOF on a terminal when no payload is needed.
    $raw = $mode === 'requirements' || stream_isatty(STDIN)
        ? ''
        : stream_get_contents(STDIN, 65537);
    if ($raw === false || strlen($raw) > 65536) {
        provisionFail('Entrada de configuração inválida ou muito grande.');
    }
    $data = trim($raw) === '' ? [] : json_decode($raw, true, 32, JSON_THROW_ON_ERROR);
    unset($raw);
    if (!is_array($data)) {
        provisionFail('A configuração precisa ser um objeto JSON.');
    }
    if (!is_readable($root . '/vendor/autoload.php') || !is_file($root . '/bin/console')) {
        provisionFail('Pacote GLPI incompleto: autoload ou console ausente.');
    }
    if (!chdir($root)) {
        provisionFail('Não foi possível acessar o diretório GLPI.');
    }

    // The GLPI Application constructor also reads ArgvInput. Its actual input is
    // supplied below through ArrayInput, and contains no process-list secrets.
    $_SERVER['argv'] = [$root . '/bin/console'];
    $_SERVER['argc'] = 1;
    require $root . '/vendor/autoload.php';

    /**
     * GLPI's installer requires ConsoleOutputInterface (including sections).
     * Keep its diagnostic streams in memory: an upstream error must never echo
     * a supplied database password or a serialized command input.
     */
    final class ProvisionConsoleOutput extends \Symfony\Component\Console\Output\StreamOutput implements \Symfony\Component\Console\Output\ConsoleOutputInterface
    {
        private \Symfony\Component\Console\Output\OutputInterface $errorOutput;
        private array $sections = [];

        public function __construct()
        {
            parent::__construct(fopen('php://temp', 'w+'), self::VERBOSITY_NORMAL, false);
            $this->errorOutput = new \Symfony\Component\Console\Output\StreamOutput(fopen('php://temp', 'w+'));
        }

        public function getErrorOutput(): \Symfony\Component\Console\Output\OutputInterface
        {
            return $this->errorOutput;
        }

        public function setErrorOutput(\Symfony\Component\Console\Output\OutputInterface $error): void
        {
            $this->errorOutput = $error;
        }

        public function section(): \Symfony\Component\Console\Output\ConsoleSectionOutput
        {
            return new \Symfony\Component\Console\Output\ConsoleSectionOutput(
                $this->getStream(), $this->sections, $this->getVerbosity(), false, $this->getFormatter()
            );
        }
    }

    $kernel = new \Glpi\Kernel\Kernel();
    $application = new \Glpi\Console\Application($kernel);
    $application->setAutoExit(false);
    $application->setCatchExceptions(false);

    /** Run a genuine upstream command without starting another PHP process. */
    $console = static function (string $command, array $arguments = []) use ($application): void {
        $input = new \Symfony\Component\Console\Input\ArrayInput(array_merge([
            'command' => $command,
            '--no-interaction' => true,
            '--no-ansi' => true,
        ], $arguments));
        $input->setInteractive(false);
        $result = $application->run($input, new ProvisionConsoleOutput());
        if ($result !== 0) {
            provisionFail('Falha no comando GLPI ' . $command . ' (código ' . $result . ').');
        }
    };

    /** check_requirements itself returns 0 even when requirements fail. */
    $requirements = static function (bool $needDatabase): void {
        global $DB;
        if ($needDatabase && (!($DB instanceof DBmysql) || !$DB->connected)) {
            provisionFail('O GLPI não conseguiu estabelecer a conexão com o banco.');
        }
        $db = $DB instanceof DBmysql && $DB->connected ? $DB : null;
        $list = (new \Glpi\System\RequirementsManager())->getCoreRequirementList($db);
        $failures = [];
        foreach ($list as $requirement) {
            if ($requirement->isOutOfContext() || $requirement->isValidated()) {
                continue;
            }
            if (!$requirement->isOptional() || $requirement->isRecommendedForSecurity()) {
                $failures[] = $requirement->getTitle();
            }
        }
        if ($failures !== []) {
            provisionFail('Requisitos GLPI reprovados: ' . implode('; ', $failures) . '.');
        }
    };

    if ($mode === 'install') {
        if (file_exists(GLPI_CONFIG_DIR . '/config_db.php')) {
            provisionFail('A configuração de banco já existe; instalação recusada.');
        }
        $requirements(false);
        $console('database:install', [
            '--db-host' => $data['db_host'] ?? 'localhost',
            '--db-name' => requiredString($data, 'db_name'),
            '--db-user' => requiredString($data, 'db_user'),
            '--db-password' => requiredString($data, 'db_password'),
            '--default-language' => requiredString($data, 'language'),
            '--no-telemetry' => true,
        ]);
        unset($data['db_password']);
        if (!file_exists(GLPI_CONFIG_DIR . '/config_db.php') || !(new GLPIKey())->keyExists()) {
            provisionFail('Instalação não criou configuração e chave de criptografia.');
        }
    } elseif ($mode === 'requirements') {
        $requirements(false);
    } elseif ($mode === 'harden') {
        global $DB;
        $requirements(true);
        $password = requiredString($data, 'admin_password');
        $language = requiredString($data, 'language');
        $timezone = requiredString($data, 'timezone');
        $url = requiredString($data, 'url');
        if (strlen($password) < 20 || strlen($password) > 72 || preg_match('/[\x00-\x1f\x7f]/', $password)) {
            provisionFail('A senha administrativa precisa ter entre 20 e 72 bytes, sem controles.');
        }
        if (!in_array($timezone, timezone_identifiers_list(), true)) {
            provisionFail('Fuso horário inválido.');
        }
        if (!preg_match('/^[a-z]{2,3}_[A-Z]{2,3}$/D', $language)) {
            provisionFail('Idioma inválido.');
        }
        if (filter_var($url, FILTER_VALIDATE_URL) === false || !in_array(parse_url($url, PHP_URL_SCHEME), ['https', 'http'], true)) {
            provisionFail('URL de acesso inválida.');
        }
        $admin = new User();
        if (!$admin->getFromDBbyName('glpi')) {
            provisionFail('Conta administrativa glpi não encontrada.');
        }
        $updated = Session::callAsSystem(static fn() => $admin->update([
            'id' => $admin->getID(),
            'password' => $password,
            'password2' => $password,
            'is_active' => 1,
            'language' => $language,
            'timezone' => $timezone,
        ]));
        if (!$updated || !$admin->getFromDBbyName('glpi') || !password_verify($password, $admin->fields['password'])) {
            provisionFail('Não foi possível aplicar e verificar a senha administrativa.');
        }
        unset($password, $data['admin_password']);
        foreach (['tech', 'normal', 'post-only'] as $name) {
            $user = new User();
            if (!$user->getFromDBbyName($name)) {
                provisionFail('Conta padrão não encontrada: ' . $name . '.');
            }
            if (!Session::callAsSystem(static fn() => $user->update(['id' => $user->getID(), 'is_active' => 0]))) {
                provisionFail('Não foi possível desativar uma conta padrão.');
            }
            $user->getFromDBbyName($name);
            if ((int) $user->fields['is_active'] !== 0) {
                provisionFail('A desativação de uma conta padrão não persistiu.');
            }
        }
        Session::callAsSystem(static function () use ($language, $timezone, $url): void {
            Config::setConfigurationValues('core', [
                'language' => $language,
                'timezone' => $timezone,
                'url_base' => rtrim($url, '/'),
                'use_password_security' => '1',
                'password_min_length' => '12',
                'password_need_number' => '1',
                'password_need_letter' => '1',
                'password_need_caps' => '1',
                'password_need_symbol' => '1',
            ]);
        });
        $expectedSettings = [
            'language' => $language, 'timezone' => $timezone, 'url_base' => rtrim($url, '/'),
            'use_password_security' => '1', 'password_min_length' => '12',
            'password_need_number' => '1', 'password_need_letter' => '1',
            'password_need_caps' => '1', 'password_need_symbol' => '1',
        ];
        $actualSettings = Config::getConfigurationValues('core', array_keys($expectedSettings));
        foreach ($expectedSettings as $key => $value) {
            if (($actualSettings[$key] ?? null) !== $value) {
                provisionFail('Configuração GLPI não persistiu: ' . $key . '.');
            }
        }
        // Preserve disabled actions and all frequencies. Only switch actions
        // whose allowmode explicitly permits the external scheduler.
        foreach ($DB->request(['FROM' => 'glpi_crontasks']) as $row) {
            if (((int) $row['allowmode'] & CronTask::MODE_EXTERNAL) === 0) {
                continue;
            }
            $task = new CronTask();
            if (!Session::callAsSystem(static fn() => $task->update([
                'id' => (int) $row['id'], 'mode' => CronTask::MODE_EXTERNAL,
            ]))) {
                provisionFail('Não foi possível configurar uma ação automática em modo CLI.');
            }
        }
        // Generate both OAuth keys before config becomes read-only to PHP-FPM.
        \Glpi\OAuth\Server::generateKeys();
        if (!\Glpi\OAuth\Server::checkKeys() || (new GLPIKey())->hasReadErrors()) {
            provisionFail('As chaves de segurança GLPI não foram validadas.');
        }
        $console('database:enable_timezones');
    } elseif ($mode === 'verify') {
        global $DB;
        $requirements(true);
        $console('database:is_up_to_date');
        $console('database:check_schema_integrity');
        $settings = Config::getConfigurationValues('core', [
            'language', 'timezone', 'url_base', 'use_password_security', 'password_min_length',
            'password_need_number', 'password_need_letter', 'password_need_caps', 'password_need_symbol',
        ]);
        if (!isset($settings['timezone']) || !in_array($settings['timezone'], timezone_identifiers_list(), true)) {
            provisionFail('O fuso horário padrão GLPI não está configurado.');
        }
        if (!isset($settings['language']) || !preg_match('/^[a-z]{2,3}_[A-Z]{2,3}$/D', $settings['language'])) {
            provisionFail('O idioma padrão GLPI não está configurado.');
        }
        if (!isset($settings['url_base']) || filter_var($settings['url_base'], FILTER_VALIDATE_URL) === false
            || !in_array(parse_url($settings['url_base'], PHP_URL_SCHEME), ['http', 'https'], true)) {
            provisionFail('A URL de acesso GLPI não está configurada.');
        }
        if ((int) ($settings['password_min_length'] ?? 0) < 12) {
            provisionFail('A política GLPI permite senhas com menos de 12 caracteres.');
        }
        foreach (['use_password_security', 'password_need_number', 'password_need_letter', 'password_need_caps', 'password_need_symbol'] as $key) {
            if ((int) ($settings[$key] ?? 0) !== 1) {
                provisionFail('A política de complexidade de senhas GLPI não está ativa.');
            }
        }
        $admin = new User();
        if (!$admin->getFromDBbyName('glpi') || (int) $admin->fields['is_active'] !== 1 || password_verify('glpi', $admin->fields['password'])) {
            provisionFail('A conta administrativa não está protegida.');
        }
        if (empty($admin->fields['password_last_update'])) {
            provisionFail('A senha administrativa não possui data de atualização.');
        }
        if (isset($data['admin_password']) && !password_verify(requiredString($data, 'admin_password'), $admin->fields['password'])) {
            provisionFail('A senha administrativa não confere.');
        }
        unset($data['admin_password']);
        foreach (['tech', 'normal', 'post-only'] as $name) {
            $user = new User();
            if ($user->getFromDBbyName($name) && (int) $user->fields['is_active'] !== 0) {
                provisionFail('Uma conta padrão permanece ativa.');
            }
        }
        $expected = [];
        foreach (['language', 'timezone'] as $key) {
            if (isset($data[$key])) {
                $expected[$key] = requiredString($data, $key);
            }
        }
        if (isset($data['url'])) {
            $expected['url_base'] = rtrim(requiredString($data, 'url'), '/');
        }
        if ($expected !== []) {
            $actual = Config::getConfigurationValues('core', array_keys($expected));
            foreach ($expected as $key => $value) {
                if (($actual[$key] ?? null) !== $value) {
                    provisionFail('Configuração GLPI não persistiu: ' . $key . '.');
                }
            }
        }
        foreach ($DB->request(['FROM' => 'glpi_crontasks']) as $row) {
            if (((int) $row['allowmode'] & CronTask::MODE_EXTERNAL) !== 0 && (int) $row['mode'] !== CronTask::MODE_EXTERNAL) {
                provisionFail('Uma ação automática compatível não está configurada em modo CLI.');
            }
        }
        if (!\Glpi\OAuth\Server::checkKeys() || (new GLPIKey())->hasReadErrors()) {
            provisionFail('Chaves de segurança inválidas.');
        }
        if (!$DB->use_timezones) {
            provisionFail('Suporte a fusos horários não foi ativado.');
        }
    }
    unset($data);
    fwrite(STDOUT, '[OK] Administração GLPI: ' . $mode . ".\n");
} catch (Throwable $error) {
    // Never print arbitrary upstream exception messages: SQL diagnostics and
    // framework exceptions can contain arguments supplied to the command.
    $safe = $error instanceof RuntimeException && str_starts_with($error->getFile(), __DIR__)
        ? $error->getMessage()
        : 'A operação GLPI falhou (' . get_class($error) . ').';
    fwrite(STDERR, '[ERRO] ' . $safe . "\n");
    exit(1);
}
